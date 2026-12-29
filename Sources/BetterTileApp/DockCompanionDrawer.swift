// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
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
                .font(.system(size: min(placement.bar.wraps && placement.bar.toolsLength >= 34 ? 16 : 14,
                                        placement.bar.thickness - 5), weight: .medium))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(DockButtonStyle.tool(in: placement.bar))
        .accessibilityLabel(label)
        .help(placement.isCollapsed ? "Windows and workspaces. Control-click for icon view." : label)
    }
}

/// The caller supplies eligible windows in display order and owns all actions.
/// App hover uses DockWindowPreview. The drawer groups windows, workspaces, layouts and modes.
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
        var mode: LayoutMode? = nil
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
    var modes: [Action] = []
    var thumbnails: WindowThumbnails? = nil
    var grid = false
    var otherWindows: (() -> Void)? = nil
    var addDesktop: (() -> Void)? = nil
    @State private var highlighted: WindowID?
    /// Only the explicit List and Grid drawers search. Call `prepareSearch()`
    /// after every other input is final.
    var search: DockDrawerSearch? = nil
    var toggleSearch: (() -> Void)? = nil
    var changePresentation: (() -> Void)? = nil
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
        DockButtonStyle(radius: numberRadius, highlightSize: numberSize, alignment: alignment, current: current, desktop: true)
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
        for count in [workspaces.count + (showsAdd ? 1 : 0), savedLayouts.count, modes.count] where count > 0 {
            let lines = grid ? (count + Self.columns - 1) / Self.columns : count
            let rows = CGFloat(lines) * ((grid ? Self.tileHeight : Self.actionHeight) + gap)
            if toggleSearch != nil {
                // Fit the largest section once. Switching or filtering does
                // not relocate the buttons or change the search field frame.
                height = max(height, 2 * Self.inset + Self.headerHeight + rows)
            } else {
                height += 1 + 2 * gap + Self.headerHeight + rows
            }
        }
        return height + (toggleSearch == nil ? 0 : 42)
    }

    enum Destination: String, CaseIterable {
        case windows = "Windows", workspaces = "Desktops", layouts = "Layouts", modes = "Modes"
    }

    // A long list must not bury the saved arrangements below dozens of windows.
    var shortcuts: [Destination] {
        guard contentHeight > 320, !workspaces.isEmpty || !savedLayouts.isEmpty || !modes.isEmpty else { return [] }
        var result: [Destination] = [.windows]
        if !workspaces.isEmpty { result.append(.workspaces) }
        if !savedLayouts.isEmpty { result.append(.layouts) }
        if !modes.isEmpty { result.append(.modes) }
        return result
    }

    /// Give the search model the final rows and the focus action. Call it
    /// again whenever the rows change. The model keeps searchable text and
    /// window IDs only; workspace and layout actions stay click-only.
    func prepareSearch() {
        search?.prepare(windows: windows, workspaces: workspaces, layouts: savedLayouts, modes: modes,
                        scoped: toggleSearch != nil, focus: focus)
    }

    /// Only rows in the active section are visible. Matching preserves their
    /// original order and identity.
    struct Shown {
        var windows: [Window]
        var workspaces: [Action]
        var layouts: [Action]
        var modes: [Action]
        var filtering = false
        var section: Destination?

        var isEmpty: Bool { windows.isEmpty && workspaces.isEmpty && layouts.isEmpty && modes.isEmpty }
        var first: Destination? { Destination.allCases.first(where: contains) }

        func contains(_ destination: Destination) -> Bool {
            if let section, destination != section { return false }
            return switch destination {
            case .windows: !filtering || !windows.isEmpty
            case .workspaces: !workspaces.isEmpty
            case .layouts: !layouts.isEmpty
            case .modes: !modes.isEmpty
            }
        }
    }

    // Filtering uses only the in-memory index. A scoped drawer never
    // exposes a window action while showing desktops or Saved Layouts.
    var shown: Shown {
        let section: Destination? = toggleSearch == nil ? nil : search?.section ?? .windows
        let matches = search?.matches
        func pick<Item>(_ items: [Item], _ positions: [Int]?, in destination: Destination) -> [Item] {
            guard section == nil || section == destination else { return [] }
            guard let positions else { return items }
            return positions.compactMap { items.indices.contains($0) ? items[$0] : nil }
        }
        return Shown(windows: pick(windows, matches?.windows, in: .windows),
                     workspaces: pick(workspaces, matches?.workspaces, in: .workspaces),
                     layouts: pick(savedLayouts, matches?.layouts, in: .layouts), modes: pick(modes, matches?.modes, in: .modes),
                     filtering: matches != nil, section: section)
    }

    var body: some View {
        let visible = shown
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if let search, let toggleSearch {
                    HStack(spacing: 3) {
                        sectionPicker(search)
                        if let changePresentation {
                            let label = grid ? "Show as List" : "Show as Grid"
                            Button(action: changePresentation) {
                                Image(systemName: grid ? "list.bullet" : "square.grid.2x2")
                                    .font(.system(size: 13, weight: .medium))
                                    .frame(width: 28, height: 28).contentShape(Rectangle())
                            }
                            .buttonStyle(DockButtonStyle(radius: 14))
                            .accessibilityLabel(label).help(label)
                        }
                        DetachedSearchButton(showsField: search.showsField,
                                             prompt: search.prompt, action: toggleSearch)
                    }
                    .padding(.horizontal, 10).padding(.top, 10)
                } else if !shortcuts.isEmpty {
                    sectionLinks(visible, proxy: proxy)
                        .padding(.horizontal, 10).padding(.top, 10)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Self.spacing) { rows(visible) }
                        .padding(.horizontal, Self.inset)
                }
                .scrollBounceBehavior(.basedOnSize)
                // Keep scrolling headings and rows clear of the rounded glass edge.
                .padding(.vertical, Self.inset)
            }
            .onChange(of: search?.scroll) { _, request in
                switch request?.target {
                case .top: if let first = self.shown.first { proxy.scrollTo(first, anchor: .top) }
                case .window(let id): proxy.scrollTo(id)
                case nil: break
                }
            }
        }
    }

    private func sectionPicker(_ search: DockDrawerSearch) -> some View {
        EvenSpacing {
            ForEach(Destination.allCases, id: \.self) { section in
                let selected = (search.section ?? .windows) == section
                Button { search.select(section) } label: {
                    Text(section.rawValue)
                        .font(.subheadline.weight(selected ? .semibold : .medium))
                        .lineLimit(1).fixedSize()
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(DockButtonStyle(radius: 13, selected: selected))
                .accessibilityLabel("Show " + section.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(.primary.opacity(0.07), in: Capsule())
    }

    /// Every name keeps its whole word and has the same space on both sides.
    /// Four equal parts would cut off the longest.
    private struct EvenSpacing: Layout {
        private func widths(_ subviews: Subviews) -> [CGFloat] { subviews.map { $0.sizeThatFits(.unspecified).width } }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let names = widths(subviews).reduce(0, +)
            return CGSize(width: max(names, proposal.width ?? names), height: subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let names = widths(subviews), space = max(0, bounds.width - names.reduce(0, +)) / CGFloat(max(names.count, 1))
            var x = bounds.minX
            for (view, name) in zip(subviews, names) {
                view.place(at: CGPoint(x: x, y: bounds.minY), proposal: .init(width: name + space, height: bounds.height))
                x += name + space
            }
        }
    }

    private func sectionLinks(_ visible: Shown, proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 2) {
            ForEach(shortcuts, id: \.self) { destination in
                let available = visible.contains(destination)
                let title = destination == .workspaces ? desktopTitle : destination.rawValue
                Button { proxy.scrollTo(destination, anchor: .top) } label: {
                    Text(title).font(.callout.weight(.medium)).lineLimit(1)
                        .minimumScaleFactor(0.84)
                        .foregroundStyle(available ? HierarchicalShapeStyle.primary : .tertiary)
                        .padding(.horizontal, 4).frame(height: 26).contentShape(Rectangle())
                }
                .buttonStyle(DockButtonStyle())
                .disabled(!available)
                .accessibilityLabel("Show " + title)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(3).background(.primary.opacity(0.07), in: Capsule())
    }

    @ViewBuilder var rows: some View { rows(shown) }

    @ViewBuilder private func rows(_ shown: Shown) -> some View {
        let app = previewApp
        let selected = search?.selection
        let named = highlighted ?? selected
        let hovered = grid && named != nil ? shown.windows.first(where: { $0.id == named }) : nil
        if shown.isEmpty {
            if shown.filtering {
                noResults
            } else if let section = shown.section, section != .windows {
                Label(section == .layouts ? "No Saved Layouts" : section == .modes ? "No window modes available" : "No desktops available",
                      systemImage: section == .workspaces ? "rectangle.3.group" : "rectangle.split.2x1")
                    .font(.callout).foregroundStyle(.primary.opacity(0.86))
                    .frame(maxWidth: .infinity, minHeight: Self.headerHeight + Self.spacing + Self.actionHeight)
            }
        }
        if shown.contains(.windows) {
            HStack(spacing: 0) {
                heading(hovered?.name ?? app ?? (shown.section == nil ? "Windows" : "Open windows"),
                        count: shown.windows.count)
                if !shown.windows.isEmpty, let otherWindows {
                    OtherWindowsButton(perform: otherWindows).frame(width: 26, height: Self.headerHeight)
                }
            }
            .id(Destination.windows)
            if shown.windows.isEmpty {
                if let otherWindows {
                    Button("Hidden Windows and Settings…", action: otherWindows)
                        .padding(.horizontal, 8).frame(height: Self.actionHeight)
                } else {
                    Label("No open windows", systemImage: "macwindow")
                        .foregroundStyle(.primary.opacity(0.80)).padding(.horizontal, 8)
                        .frame(height: Self.actionHeight)
                }
            } else if grid {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: Self.columns),
                          spacing: Self.spacing) {
                    ForEach(shown.windows) { window in
                        windowButton(window, selected: window.id == selected) {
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
                ForEach(shown.windows) { window in
                    windowButton(window, selected: window.id == selected) { windowRow(window, showsApp: app == nil) }
                }
            }
        }
        if !shown.workspaces.isEmpty {
            actions(shown.workspaces, destination: .workspaces, title: desktopTitle, symbol: "rectangle.3.group",
                    verb: "Open workspace", divider: shown.contains(.windows), adds: !shown.filtering)
        }
        if !shown.layouts.isEmpty {
            actions(shown.layouts, destination: .layouts, title: "Saved Layouts", symbol: "rectangle.split.2x1",
                    verb: "Apply Saved Layout", divider: shown.contains(.windows) || !shown.workspaces.isEmpty)
        }
        if !shown.modes.isEmpty {
            actions(shown.modes, destination: .modes, title: "Window mode of this desktop", symbol: "rectangle.split.2x1",
                    verb: "Use", divider: shown.contains(.windows) || !shown.workspaces.isEmpty || !shown.layouts.isEmpty)
        }
    }

    // Fits the shortest drawer: one heading and one row.
    private var noResults: some View {
        let query = search?.query.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return VStack(spacing: 3) {
            Label("No results for “\(query)”", systemImage: "magnifyingglass")
                .font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            Text(search?.suggestion ?? "Try a window, app, desktop or layout name.")
                .font(.caption).foregroundStyle(.primary.opacity(0.80)).lineLimit(1)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .frame(height: Self.headerHeight + Self.spacing + Self.actionHeight)
        .accessibilityElement(children: .combine)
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

    @ViewBuilder private func actions(_ items: [Action], destination: Destination, title: String, symbol: String,
                                      verb: String, divider: Bool = true, adds: Bool = true) -> some View {
        if divider {
            Divider().frame(height: 1).padding(.horizontal, 8)
        }
        heading(title, count: items.count).id(destination)
        if grid {
            let alignment: Alignment = items.contains(where: { $0.caption != nil }) ? .top : .center
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: Self.columns),
                      spacing: Self.spacing) {
                actionButtons(items, symbol: symbol, verb: verb, alignment: alignment)
                if destination == .workspaces, adds, let addDesktop {
                    Button(action: addDesktop) {
                        Image(systemName: "plus").font(.title3.weight(.medium))
                            .frame(width: Self.numberSize.width, height: Self.numberSize.height)
                            .overlay(RoundedRectangle(cornerRadius: Self.numberRadius)
                                .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
                            .frame(maxWidth: .infinity).frame(height: Self.tileHeight, alignment: alignment)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(DockButtonStyle(radius: Self.numberRadius, highlightSize: Self.numberSize, alignment: alignment))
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
                                .frame(width: Self.numberSize.width, height: Self.numberSize.height)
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
        } else if let mode = item.mode {
            LayoutGlyphView(.mode(mode), size: grid ? 24 : 20)
        } else {
            Image(systemName: symbol).resizable().scaledToFit().foregroundStyle(.primary.opacity(0.85))
        }
    }

    private func windowButton(_ window: Window, selected: Bool = false,
                              @ViewBuilder content: () -> some View) -> some View {
        Button { focus(window.id) } label: { content().contentShape(Rectangle()) }
            .buttonStyle(grid ? DockButtonStyle(radius: 14, highlightSize: CGSize(width: 52, height: 52), selected: selected)
                         : DockButtonStyle(selected: selected))
            .accessibilityLabel("Focus \(window.label)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help("Focus \(window.label)")
            .id(window.id)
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
                Text(window.name).foregroundStyle(.primary.opacity(app.isEmpty ? 1 : 0.88))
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
    /// Moves the background when its center differs from the button's.
    var highlightOffset = CGSize.zero
    var alignment: Alignment = .center
    var current = false
    var desktop = false
    /// An overflow strip receives hover above the buttons it covers.
    var stripHover: Bool?
    /// The search's keyboard choice. It differs from hover and the current desktop.
    var selected = false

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
        @State private var localHover = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: style.radius, style: .continuous)
            let solid = SwitchingSelection.solid(.desktop, contrast: contrast, reduceTransparency: reduceTransparency)
            let ink = style.current && solid ? Color(nsColor: PickerText.selectedLabelColor) : .primary
            let hovered = style.stripHover ?? localHover
            let pressed = configuration.isPressed
            let increased = contrast == .increased
            configuration.label
                .foregroundStyle(ink)
                .background(alignment: style.alignment) {
                    ZStack {
                        if style.desktop || style.current {
                            Color.clear.modifier(SwitchingSelection(surface: .desktop, selected: style.current,
                                                                   radius: style.radius))
                        }
                        if style.selected && !style.current {
                            shape.fill(Color.accentColor.opacity(increased ? 0.40 : 0.24))
                            shape.strokeBorder(Color.accentColor.opacity(increased ? 1 : 0.55), lineWidth: increased ? 1.5 : 1)
                        }
                        if enabled && (hovered || pressed) {
                            shape.fill(ink.opacity(pressed ? 0.21 : 0.12))
                            if !style.current {
                                shape.strokeBorder(increased ? ink : ink.opacity(0.18), lineWidth: increased ? 1.5 : 0.5)
                            }
                        }
                    }
                    .frame(width: style.highlightSize?.width, height: style.highlightSize?.height)
                    .offset(style.highlightOffset)
                    .allowsHitTesting(false)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
                    .animation(ChromeButtonFeedback.pressAnimation(reduceMotion: reduceMotion), value: pressed)
                }
                // Follow the pointer even while the strip decides, so the
                // value is right when it stops.
                .onHover { localHover = $0 }
        }
    }
}

/// Filters the explicit List and Grid drawers while the user types. The
/// search field, its keys and its glass live outside the drawer. Return and
/// the arrow keys reach windows only. Desktops, workspaces, Saved Layouts and modes
/// act only on a deliberate click.
@MainActor @Observable final class DockDrawerSearch {
    /// Positions in the drawer's own arrays, in their original order.
    struct Matches: Equatable {
        var windows: [Int] = []
        var workspaces: [Int] = []
        var layouts: [Int] = []
        var modes: [Int] = []

        var isEmpty: Bool { windows.isEmpty && workspaces.isEmpty && layouts.isEmpty && modes.isEmpty }
    }

    /// The serial makes a repeated target scroll again.
    struct ScrollRequest: Equatable {
        enum Target: Equatable { case top, window(WindowID) }
        let target: Target
        let serial: Int
    }

    static let space = DetachedSearchGeometry.space
    let presentation = DetachedSearchPresentation()
    var fieldRevision: UInt64 { presentation.revision }
    var showsField: Bool {
        get { presentation.isOpen }
        set { presentation.isOpen = newValue }
    }

    typealias Section = DockCompanionDrawer.Destination
    private(set) var section: Section?
    @ObservationIgnored private var queries: [Section: String] = [:]
    @ObservationIgnored weak var field: PickerSearchField?

    var prompt: String {
        section.map { "Search " + $0.rawValue.lowercased() } ?? "Search windows, desktops and layouts"
    }

    var suggestion: String {
        switch section {
        case .windows: "Try a window title or app name."
        case .workspaces: "Try a desktop number or workspace name."
        case .layouts: "Try a Saved Layout name."
        case .modes: "Try Manual, Adaptive or Tabbed."
        case nil: "Try a window, app, desktop or layout name."
        }
    }

    func select(_ next: Section) {
        guard let section, section != next, (field?.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        queries[section] = query
        self.section = next
        let restored = queries[next] ?? ""
        if query == restored { refilter(keepingSelection: false, scrolls: true) }
        else { query = restored }
    }

    func nextSection(reverse: Bool) -> Bool {
        let sections = Section.allCases
        guard let section, let current = sections.firstIndex(of: section) else { return false }
        select(sections[(current + (reverse ? sections.count - 1 : 1)) % sections.count])
        return true
    }

    func collapse() {
        showsField = false
        queries.removeAll()
        query = ""
        selection = nil
    }

    var query = "" {
        didSet { if query != oldValue { refilter(keepingSelection: false, scrolls: true) } }
    }
    /// `nil` while the query is blank. Show all rows in the current section.
    private(set) var matches: Matches?
    /// The window that Return focuses. A new query selects its first window.
    private(set) var selection: WindowID?
    private(set) var scroll: ScrollRequest?

    @ObservationIgnored private var windowIDs: [WindowID] = []
    @ObservationIgnored private var windowText: [String] = []
    @ObservationIgnored private var workspaceText: [String] = []
    @ObservationIgnored private var layoutText: [String] = []
    @ObservationIgnored private var modeText: [String] = []
    @ObservationIgnored private var focus: ((WindowID) -> Void)?
    @ObservationIgnored private var serial = 0

    init() {}

    var isSearching: Bool { matches != nil }

    /// The windows that the arrow keys and Return can reach, in drawer order.
    var reachableWindows: [WindowID] {
        guard section == nil || section == .windows else { return [] }
        guard let matches else { return windowIDs }
        return matches.windows.compactMap { windowIDs.indices.contains($0) ? windowIDs[$0] : nil }
    }

    /// `DockCompanionDrawer.prepareSearch()` calls this. A refresh keeps the
    /// query and keeps the selection while it still matches.
    func prepare(windows: [DockCompanionDrawer.Window], workspaces: [DockCompanionDrawer.Action],
                 layouts: [DockCompanionDrawer.Action], modes: [DockCompanionDrawer.Action] = [], scoped: Bool = false, focus: @escaping (WindowID) -> Void) {
        if scoped, section == nil { section = .windows }
        windowIDs = windows.map(\.id)
        windowText = windows.map {
            Self.searchable([$0.app, $0.name, $0.workspace, $0.destination?.desktop, $0.destination?.display])
        }
        workspaceText = workspaces.map { action in
            Self.searchable([action.title, action.caption, action.number.map { "\($0)" },
                             action.number.map { "Desktop \($0)" }])
        }
        layoutText = layouts.map { Self.searchable([$0.title, $0.caption]) }
        modeText = modes.map { Self.searchable([$0.title, "Mode"]) }
        self.focus = focus
        refilter(keepingSelection: true, scrolls: false)
    }

    /// Up and Down. Selection stops at the first and last window.
    func move(reverse: Bool) {
        let pool = reachableWindows
        guard !pool.isEmpty else { return }
        let index: Int
        if let selection, let current = pool.firstIndex(of: selection) {
            index = reverse ? max(current - 1, 0) : min(current + 1, pool.count - 1)
        } else {
            index = reverse ? pool.count - 1 : 0
        }
        selection = pool[index]
        request(.window(pool[index]))
    }

    /// Return. Focuses the selected window, or the first match of a query.
    /// It never opens a workspace or applies a Saved Layout.
    @discardableResult func commit() -> Bool {
        guard let focus else { return false }
        let pool = reachableWindows
        guard let id = selection.flatMap({ pool.contains($0) ? $0 : nil }) ?? (isSearching ? pool.first : nil)
        else { return false }
        focus(id)
        return true
    }

    /// Keep the last section and its filtered rows in the fading view.
    /// A drawer that opens during the fade gets its own search state.
    func endPresentation(animated: Bool) -> DockDrawerSearch {
        guard animated, section != nil else { reset(); return self }
        releaseIndex()
        return DockDrawerSearch()
    }

    private func releaseIndex() {
        field = nil
        focus = nil
        queries.removeAll()
        windowIDs = []
        windowText = []
        workspaceText = []
        layoutText = []
        modeText = []
    }

    func reset() {
        releaseIndex()
        showsField = false
        section = nil
        if !query.isEmpty { query = "" }
        if matches != nil { matches = nil }
        if selection != nil { selection = nil }
        if scroll != nil { scroll = nil }
    }

    private func refilter(keepingSelection: Bool, scrolls: Bool) {
        let terms = Self.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        let next: Matches? = terms.isEmpty ? nil : Matches(
            windows: section == nil || section == .windows ? Self.positions(windowText, terms) : [],
            workspaces: section == nil || section == .workspaces ? Self.positions(workspaceText, terms) : [],
            layouts: section == nil || section == .layouts ? Self.positions(layoutText, terms) : [],
            modes: section == nil || section == .modes ? Self.positions(modeText, terms) : [])
        if next != matches { matches = next }
        let pool = reachableWindows
        let chosen: WindowID?
        if keepingSelection, let selection, pool.contains(selection) {
            chosen = selection
        } else {
            chosen = next == nil ? nil : pool.first
        }
        if chosen != selection { selection = chosen }
        if scrolls { request(.top) }
    }

    private func request(_ target: ScrollRequest.Target) {
        serial += 1
        scroll = ScrollRequest(target: target, serial: serial)
    }

    // Every term must appear in some field. Case, accents and width do not count.
    private static func positions(_ text: [String], _ terms: [String]) -> [Int] {
        text.indices.filter { index in terms.allSatisfy { text[index].contains($0) } }
    }

    private static func searchable(_ fields: [String?]) -> String {
        fold(fields.compactMap { $0 }.joined(separator: "\n"))
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

struct DockDrawerSurface: View {
    let drawer: DockCompanionDrawer
    let search: DockDrawerSearch
    let size: CGSize
    let appearance: OverlayAppearance
    let finish: DesktopBarFinish
    let didCollapse: () -> Void

    var body: some View {
        drawer
            .frame(width: size.width, height: size.height)
            .dockGlass(appearance, finish: finish)
            .clippedToPanel()
            .modifier(DetachedSearch(presentation: search.presentation, width: size.width, appearance: appearance,
                                     finish: finish, didCollapse: didCollapse) {
                if search.showsField {
                    DockSearchField(search: search, onCancel: { drawer.toggleSearch?() })
                }
            })
    }
}

struct DockSearchField: NSViewRepresentable {
    let search: DockDrawerSearch
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> PickerSearchField {
        let field = PickerSearchField(text: search.query, prompt: "Search")
        search.field = field
        field.setAccessibilityLabel(search.prompt)
        field.delegate = context.coordinator
        field.fillOpacity = 0
        return field
    }

    func updateNSView(_ field: PickerSearchField, context: Context) {
        context.coordinator.owner = self
        field.setAccessibilityLabel(search.prompt)
        field.setAccessibilityHelp(search.section == .windows
            ? "Use arrows and Return to switch windows. Tab changes section. Escape closes search."
            : "Choose a result to open it. Tab changes section. Escape closes search.")
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() != true, field.stringValue != search.query {
            field.stringValue = search.query
        }
    }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var owner: DockSearchField
        init(_ owner: DockSearchField) { self.owner = owner }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? PickerSearchField, owner.search.showsField,
                  (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            owner.search.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText(), owner.search.showsField else { return false }
            switch selector {
            case #selector(NSResponder.moveDown(_:)): owner.search.move(reverse: false)
            case #selector(NSResponder.moveUp(_:)): owner.search.move(reverse: true)
            case #selector(NSResponder.insertTab(_:)): return owner.search.nextSection(reverse: false)
            case #selector(NSResponder.insertBacktab(_:)): return owner.search.nextSection(reverse: true)
            case #selector(NSResponder.insertNewline(_:)): owner.search.commit()
            case #selector(NSResponder.cancelOperation(_:)): owner.onCancel()
            default: return false
            }
            return true
        }
    }
}
