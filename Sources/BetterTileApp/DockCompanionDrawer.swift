// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import SwiftUI

/// Choose the presentation before the panel opens so its hit region and glass
/// can use the same fitted frame. The panel supplies the capsule background.
struct DockCompanionControl: View {
    let placement: DockCompanionPlacement
    let open: (Bool) -> Void

    var body: some View {
        if placement.isCollapsed {
            button(grid: false)
                .contextMenu {
                    Button("Show as List", systemImage: "list.bullet") { open(false) }
                    Button("Show as Icons", systemImage: "square.grid.2x2") { open(true) }
                }
                .accessibilityAction(named: "Show as Icons") { open(true) }
        } else {
            let horizontal = (placement.edge == .bottom) != placement.bar.wraps
            let layout = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            let divider = min(16, placement.bar.thickness - 6)
            layout {
                button(grid: false)
                Rectangle().fill(.separator)
                    .frame(width: horizontal ? 1 : divider, height: horizontal ? divider : 1)
                    .accessibilityHidden(true)
                button(grid: true)
            }
        }
    }

    private func button(grid: Bool) -> some View {
        let label = grid ? "Show windows as icons" : "Show windows as a list"
        return Button { open(grid) } label: {
            Image(systemName: grid ? "square.grid.2x2.fill" : "list.bullet")
                .font(.system(size: min(14, placement.bar.thickness - 5), weight: .medium))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(DockButtonStyle.tool(in: placement.bar))
        .accessibilityLabel(label)
        .help(placement.isCollapsed ? "Windows and workspaces. Control-click for icon view." : label)
    }
}

/// The caller supplies eligible windows in display order and owns all actions.
/// App hover uses DockWindowPreview. The drawer groups windows, workspaces and layouts.
struct DockCompanionDrawer: View {
    struct Window: Identifiable {
        let id: WindowID
        let appName: String
        let title: String
        var workspace: String = ""
        var destination: WindowDestination?
        var icon: Image? = nil
        var canCloseOrMinimize = false
        var isRestore = false

        var app: String { appName.trimmingCharacters(in: .whitespacesAndNewlines) }
        var name: String {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Untitled window" : trimmed
        }
        var image: Image { icon ?? Image(systemName: "macwindow") }

        var label: String {
            if isRestore { return name + " · " + app }
            let summary = app.isEmpty || app == name ? name : "\(app) — \(name)"
            return workspace.isEmpty ? summary : "\(summary) · \(workspace)"
        }
    }

    struct Action: Identifiable {
        let id: String
        let title: String
        var layout: SavedLayoutDocument? = nil
        var verb: String? = nil
        var number: Int?
        var caption: String?
        var badge: String?
        var current = false
        let perform: @MainActor () -> Void
    }

    let windows: [Window]
    var workspaces: [Action] = []
    var savedLayouts: [Action] = []
    var thumbnails: WindowThumbnails? = nil
    var grid = false
    var otherWindows: (() -> Void)? = nil
    var addDesktop: (() -> Void)? = nil
    @State private var highlighted: WindowID?
    let focus: (WindowID) -> Void

    private static let inset: CGFloat = 10
    private static let spacing: CGFloat = 4
    private static let headerHeight: CGFloat = 20
    private static let actionHeight: CGFloat = 30
    private static let columns = 4
    private static let iconHeight: CGFloat = 60
    private static let tileHeight: CGFloat = 48
    private static let numberSize = CGSize(width: 34, height: 30)
    private static let numberRadius: CGFloat = 9

    private static func numberStyle(alignment: Alignment, current: Bool = false) -> DockButtonStyle {
        DockButtonStyle(radius: numberRadius, highlightSize: numberSize, alignment: alignment, current: current)
    }

    private var showsAdd: Bool { grid && addDesktop != nil && !workspaces.isEmpty }
    private var windowHeight: CGFloat { thumbnails == nil ? Self.actionHeight : 66 }
    private var desktopTitle: String {
        workspaces.allSatisfy { $0.number != nil && $0.caption == nil } ? "Desktops" : "Workspaces"
    }

    // An app preview needs its name only once. Keep the full label for
    // VoiceOver and help, even when all the window titles are identical.
    private var previewApp: String? {
        guard workspaces.isEmpty, savedLayouts.isEmpty,
              let app = windows.first?.app, !app.isEmpty,
              windows.allSatisfy({ $0.app == app }) else { return nil }
        return app
    }

    // Reserve the same row height before and after pictures arrive. The
    // host can size the panel without instantiating offscreen SwiftUI rows.
    var contentHeight: CGFloat {
        let gap = Self.spacing
        var height = 2 * Self.inset + Self.headerHeight
        if windows.isEmpty {
            height += Self.actionHeight + gap
        } else if grid {
            let lines = (windows.count + Self.columns - 1) / Self.columns
            height += CGFloat(lines) * (Self.iconHeight + gap)
        } else {
            height += CGFloat(windows.count) * (windowHeight + gap)
        }
        for count in [workspaces.count + (showsAdd ? 1 : 0), savedLayouts.count] where count > 0 {
            height += 1 + 2 * gap + Self.headerHeight
            if grid {
                let rows = (count + Self.columns - 1) / Self.columns
                height += CGFloat(rows) * (Self.tileHeight + gap)
            } else {
                height += CGFloat(count) * (Self.actionHeight + gap)
            }
        }
        return height
    }

    enum Destination: String { case windows = "Windows", workspaces = "Workspaces", layouts = "Layouts" }

    // A long list must not bury the saved arrangements below dozens of windows.
    var shortcuts: [Destination] {
        guard contentHeight > 320, !workspaces.isEmpty || !savedLayouts.isEmpty else { return [] }
        var result: [Destination] = [.windows]
        if !workspaces.isEmpty { result.append(.workspaces) }
        if !savedLayouts.isEmpty { result.append(.layouts) }
        return result
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if !shortcuts.isEmpty {
                    HStack(spacing: 2) {
                        ForEach(shortcuts, id: \.self) { destination in
                            Button { proxy.scrollTo(destination, anchor: .top) } label: {
                                Text(destination == .workspaces ? desktopTitle : destination.rawValue).font(.callout.weight(.medium)).lineLimit(1)
                                    .frame(maxWidth: .infinity).frame(height: 26).contentShape(Rectangle())
                            }
                            .buttonStyle(DockButtonStyle())
                            .accessibilityLabel("Show " + (destination == .workspaces ? desktopTitle : destination.rawValue))
                        }
                    }
                    .padding(3).background(.primary.opacity(0.07), in: Capsule())
                    .padding(.horizontal, 10).padding(.top, 10)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Self.spacing) { rows }
                        .padding(.horizontal, Self.inset)
                }
                .scrollBounceBehavior(.basedOnSize)
                // Keep scrolling headings and rows clear of the rounded glass edge.
                .padding(.vertical, Self.inset)
            }
        }
    }

    @ViewBuilder var rows: some View {
        let app = previewApp
        let hovered = grid ? windows.first(where: { $0.id == highlighted }) : nil
        HStack(spacing: 0) {
            heading(hovered?.name ?? app ?? "Windows", count: windows.count)
            if !windows.isEmpty, let otherWindows {
                OtherWindowsButton(perform: otherWindows).frame(width: 26, height: Self.headerHeight)
            }
        }
        .id(Destination.windows)
        if windows.isEmpty {
            if let otherWindows {
                Button("Window Actions and Settings…", action: otherWindows)
                    .padding(.horizontal, 8).frame(height: Self.actionHeight)
            } else {
                Label("No open windows", systemImage: "macwindow")
                    .foregroundStyle(.primary.opacity(0.80)).padding(.horizontal, 8)
                    .frame(height: Self.actionHeight)
            }
        } else if grid {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: Self.columns),
                      spacing: Self.spacing) {
                ForEach(windows) { window in
                    windowButton(window) {
                        window.image.resizable().scaledToFit().frame(width: 42, height: 42)
                            .frame(maxWidth: .infinity).frame(height: Self.iconHeight)
                    }
                    .onHover { inside in
                        if inside { highlighted = window.id }
                        else if highlighted == window.id { highlighted = nil }
                    }
                    .onDisappear { if highlighted == window.id { highlighted = nil } }
                }
            }
        } else {
            ForEach(windows) { window in
                windowButton(window) { windowRow(window, showsApp: app == nil) }
            }
        }
        if !workspaces.isEmpty {
            actions(workspaces, destination: .workspaces, title: desktopTitle, symbol: "rectangle.3.group", verb: "Open workspace")
        }
        if !savedLayouts.isEmpty {
            actions(savedLayouts, destination: .layouts, title: "Saved Layouts", symbol: "rectangle.split.2x1", verb: "Apply Saved Layout")
        }
    }

    private func heading(_ title: String, count: Int) -> some View {
        HStack {
            Text(title).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Text(count, format: .number).monospacedDigit()
        }
        .font(.caption.weight(.semibold)).foregroundStyle(.primary.opacity(0.80))
        .padding(.horizontal, 8).frame(height: Self.headerHeight)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func actions(_ items: [Action], destination: Destination,
                                      title: String, symbol: String, verb: String) -> some View {
        Divider().frame(height: 1).padding(.horizontal, 8)
        heading(title, count: items.count).id(destination)
        if grid {
            let alignment: Alignment = items.contains(where: { $0.caption != nil }) ? .top : .center
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: Self.columns),
                      spacing: Self.spacing) {
                actionButtons(items, symbol: symbol, verb: verb, alignment: alignment)
                if destination == .workspaces, let addDesktop {
                    Button(action: addDesktop) {
                        Image(systemName: "plus").font(.title3.weight(.medium))
                            .frame(width: Self.numberSize.width, height: Self.numberSize.height)
                            .overlay(RoundedRectangle(cornerRadius: Self.numberRadius)
                                .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
                            .frame(maxWidth: .infinity).frame(height: Self.tileHeight, alignment: alignment)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(Self.numberStyle(alignment: alignment))
                    .accessibilityLabel("Add a Desktop…")
                    .help("Add a Desktop…")
                }
            }
        } else {
            actionButtons(items, symbol: symbol, verb: verb)
        }
    }

    private func actionButtons(_ items: [Action], symbol: String, verb: String, alignment: Alignment = .center) -> some View {
        ForEach(items) { item in
            Button(action: item.perform) {
                if grid {
                    VStack(spacing: 3) {
                        if let number = item.number {
                            Text(number, format: .number)
                                .font(.system(size: 18, weight: .semibold, design: .rounded))
                                .foregroundStyle(item.current ? Color.white : Color.primary)
                                .frame(width: Self.numberSize.width, height: Self.numberSize.height)
                                .background(.primary.opacity(item.current ? 0 : 0.08), in: .rect(cornerRadius: Self.numberRadius))
                                .overlay(RoundedRectangle(cornerRadius: Self.numberRadius)
                                    .strokeBorder(.primary.opacity(0.45), lineWidth: 1))
                        } else {
                            symbolView(item, symbol: symbol).frame(width: 33, height: 26)
                                .overlay(alignment: .bottomTrailing) {
                                    if let badge = item.badge {
                                        Image(systemName: badge)
                                            .font(.system(size: 12, weight: .semibold))
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, Color.accentColor)
                                            .background(Circle().fill(Color.accentColor))
                                            .offset(x: 4, y: 2)
                                    }
                                }
                        }
                        if let caption = item.caption ?? (item.number == nil ? item.title : nil) {
                            Text(caption).font(.caption.weight(.medium))
                                .lineLimit(1).minimumScaleFactor(0.8).truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity).frame(height: Self.tileHeight, alignment: alignment).contentShape(Rectangle())
                } else {
                    HStack(spacing: 9) {
                        symbolView(item, symbol: symbol).frame(width: 26, height: 20)
                        Text(item.title).lineLimit(1).truncationMode(.middle)
                    }
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: Self.actionHeight)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(grid && item.number != nil
                         ? Self.numberStyle(alignment: alignment, current: item.current)
                         : DockButtonStyle(radius: grid ? 13 : 8))
            .accessibilityLabel("\(item.verb ?? verb) \(item.title)")
            .accessibilityAddTraits(item.current ? .isSelected : [])
            .help("\(item.verb ?? verb) \(item.title)")
        }
    }

    @ViewBuilder private func symbolView(_ item: Action, symbol: String) -> some View {
        if let document = item.layout {
            Canvas { context, size in
                let panes = SavedLayoutMenuThumbnailMetrics.panes(of: document, in: size)
                for pane in panes {
                    let rect = pane.frame.insetBy(dx: -1, dy: -1)
                    guard rect.width > 0, rect.height > 0 else { continue }
                    context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .foreground)
                }
            }
            .opacity(0.86)
        } else {
            Image(systemName: symbol).resizable().scaledToFit().foregroundStyle(.primary.opacity(0.85))
        }
    }

    private func windowButton(_ window: Window, @ViewBuilder content: () -> some View) -> some View {
        Button { focus(window.id) } label: { content().contentShape(Rectangle()) }
            .buttonStyle(grid ? DockButtonStyle(radius: 14, highlightSize: CGSize(width: 52, height: 52)) : DockButtonStyle())
            .accessibilityLabel("Focus \(window.label)")
            .help("Focus \(window.label)")
    }

    private func windowRow(_ window: Window, showsApp: Bool) -> some View {
        let app = showsApp && window.app != window.name ? window.app : ""
        return HStack(spacing: 9) {
            if let thumbnails {
                WindowThumbnail(id: window.id, session: thumbnails, fallback: window.image)
                    .frame(width: 86, height: 54)
                    .background(.quinary, in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(window.name).font(.body.weight(.medium)).lineLimit(2)
                    if !app.isEmpty || !window.workspace.isEmpty {
                        Text([app, window.workspace].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.primary.opacity(0.80)).lineLimit(1)
                    }
                }
            } else {
                window.image.resizable().scaledToFit().frame(width: 20, height: 20)
                if !app.isEmpty {
                    Text(app).fontWeight(.medium)
                }
                Text(window.name).foregroundStyle(app.isEmpty ? .primary : .secondary)
                if !window.workspace.isEmpty {
                    Spacer(minLength: 0)
                    Text(window.workspace).font(.caption).foregroundStyle(.primary.opacity(0.80))
                }
            }
        }
        .lineLimit(1).truncationMode(.middle).multilineTextAlignment(.leading)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: windowHeight)
    }
}

/// Only the background changes on hover. The button keeps its full hit area.
struct DockButtonStyle: ButtonStyle {
    var radius: CGFloat = 8
    var highlightSize: CGSize?
    var alignment: Alignment = .center
    var current = false

    static func tool(in bar: DesktopBarMetrics) -> Self {
        let side = min(30, bar.lineThickness - 2, bar.toolsLength - 4)
        return Self(radius: side / 2, highlightSize: CGSize(width: side, height: side))
    }

    func makeBody(configuration: Configuration) -> some View {
        Feedback(configuration: configuration, style: self)
    }

    private struct Feedback: View {
        let configuration: Configuration
        let style: DockButtonStyle
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: style.radius, style: .continuous)
            let ink = style.current ? Color.white : .primary
            let pressed = configuration.isPressed
            let increased = contrast == .increased
            configuration.label
                .background(alignment: style.alignment) {
                    ZStack {
                        if style.current { shape.fill(Color.accentColor) }
                        if enabled && (hovered || pressed) {
                            shape.fill(ink.opacity(pressed ? 0.21 : 0.12))
                            shape.strokeBorder(increased ? ink : ink.opacity(0.18), lineWidth: increased ? 1.5 : 0.5)
                        }
                    }
                    .frame(width: style.highlightSize?.width, height: style.highlightSize?.height)
                    .allowsHitTesting(false)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
                    .animation(ChromeButtonFeedback.pressAnimation(reduceMotion: reduceMotion), value: pressed)
                }
                .onHover { hovered = $0 }
        }
    }
}
