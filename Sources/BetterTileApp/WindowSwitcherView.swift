// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import Carbon.HIToolbox
import SwiftUI

enum WindowSwitcherStyle: String, CaseIterable { case grid, list }

/// Size from the unfiltered inventory. Typing and image delivery must never
/// move the search field or change which window is under the pointer.
struct WindowSwitcherLayout {
    let columns: Int
    let cardWidth: CGFloat
    let rowHeight: CGFloat
    let spacing: CGFloat
    let inset: CGFloat
    let size: NSSize
    /// Full rows in view without scrolling.
    let visibleRows: Int

    /// The cards in view when the panel opens on this selection, which comes first.
    func opening<Row>(_ rows: [Row], selected: Int?) -> [Row] {
        guard let selected, rows.indices.contains(selected) else { return Array(rows.prefix(visibleRows * columns)) }
        let first = max(0, selected / columns + 1 - visibleRows) * columns
        let shown = rows.indices.dropFirst(first).prefix(visibleRows * columns)
        return [rows[selected]] + shown.filter { $0 != selected }.map { rows[$0] }
    }

    init(style: WindowSwitcherStyle, count: Int, pictures: Bool, availableWidth: CGFloat = .infinity,
         availableHeight: CGFloat = .infinity, sizing: SwitchingSize = .medium) {
        let scale = sizing.scale
        let bodyHeight = max(1, availableHeight - DetachedSearchGeometry.space)
        if style == .list {
            columns = 1
            spacing = 0
            inset = 8
            rowHeight = max(36, ((pictures ? 64 : 42) * scale).rounded())
            let rows = min(pictures ? 7 : 8, max(count, 2))
            let width = min(availableWidth, ((pictures ? 500 : 440) * scale).rounded())
            cardWidth = max(1, width - 2 * inset)
            let fitting = max(1, min(CGFloat(rows), floor((bodyHeight - 60) / rowHeight)))
            size = NSSize(width: width, height: min(bodyHeight, fitting * rowHeight + 60))
            visibleRows = Int(fitting)
            return
        }

        let width = floor(availableWidth * 0.92)
        let height = min(bodyHeight, floor(availableHeight * 0.85))
        inset = (20 * scale).rounded()
        spacing = (12 * scale).rounded()
        let contentWidth = max(1, width - 2 * inset)
        let chrome = 2 * inset + PickerMaterial.searchHeight + spacing
        let contentHeight = max(1, height - chrome)
        let preferred = (288 * scale).rounded()
        // Prefer full-size cards. A modest reduction on narrow displays
        // can make room for a second column without shrinking every grid.
        let capacity = floor((contentWidth + spacing) / (preferred + spacing))
        let minimum = contentWidth >= 2 * preferred * 0.85 + spacing ? 2 : 1
        let windows = max(count, 1)
        let limit = width.isFinite ? max(minimum, Int(min(capacity, CGFloat(windows)))) : 4
        let rows = 1 + (windows - 1) / limit
        columns = 1 + (windows - 1) / rows
        let gaps = CGFloat(columns - 1) * spacing
        cardWidth = min(preferred, floor((contentWidth - gaps) / CGFloat(columns)))
        rowHeight = min(contentHeight, max(112, (214 * scale * cardWidth / preferred).rounded()))
        let fitting = floor((contentHeight + spacing) / (rowHeight + spacing))
        let visible = min(CGFloat(rows), height.isFinite ? fitting : 3)
        visibleRows = max(1, Int(visible))
        size = NSSize(width: min(width, 2 * inset + CGFloat(columns) * cardWidth + gaps),
                      height: min(height, chrome + visible * rowHeight + (visible - 1) * spacing))
    }
}

/// Host on the shared popup glass in a key panel. Supply icons from the
/// same inventory as the rows. Rendering never queries running applications.
struct WindowSwitcherView: View {
    @State private var search = SwitcherSearch()
    let session: WindowSwitcherSession
    var appearance = OverlayAppearance()
    var style: WindowSwitcherStyle = .list
    var sizing: SwitchingSize = .medium
    var availableWidth: CGFloat = .infinity
    var availableHeight: CGFloat = .infinity
    var thumbnails: WindowThumbnails? = nil
    var otherWindows: (() -> Void)? = nil
    var windowAction: ((WindowSwitcherAction, WindowID) -> Void)? = nil
    var windowMenu: ((WindowID) -> Void)? = nil
    var icon: (WindowID) -> NSImage? = { _ in nil }

    var layout: WindowSwitcherLayout {
        .init(style: style, count: session.windowCount, pictures: thumbnails != nil,
              availableWidth: availableWidth, availableHeight: availableHeight, sizing: sizing)
    }

    var body: some View {
        let metrics = layout
        VStack(spacing: style == .grid ? metrics.spacing : 8) {
            HStack(spacing: 6) {
                Text("Windows").font(.headline)
                Text(session.results.count, format: .number)
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let otherWindows {
                    OtherWindowsButton(perform: otherWindows)
                        .frame(width: PickerMaterial.searchHeight, height: PickerMaterial.searchHeight)
                }
                DetachedSearchButton(showsField: search.presentation.isOpen, prompt: "Search windows") {
                    search.toggle()
                }
            }
            .padding(.horizontal, style == .grid ? 0 : 4)
            .padding(.top, style == .grid ? 0 : 4)

            ScrollView {
                let rows = session.results
                LazyVStack(spacing: metrics.spacing) {
                    if style == .grid {
                        let rowCount = (rows.count + metrics.columns - 1) / metrics.columns
                        ForEach(0..<rowCount, id: \.self) { index in
                            HStack(spacing: metrics.spacing) {
                                ForEach(rows.dropFirst(index * metrics.columns).prefix(metrics.columns)) { row in
                                    result(row, metrics: metrics)
                                        .frame(width: metrics.cardWidth)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .center)
                        }
                    } else {
                        ForEach(rows) { row in result(row, metrics: metrics) }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .overlay {
                if session.results.isEmpty {
                    VStack(spacing: 10) {
                        Text(session.query.isEmpty ? "No windows to switch to" : "No matching windows")
                        if session.query.isEmpty, let otherWindows {
                            Button("Hidden Windows and Settings…", action: otherWindows)
                        }
                    }
                    .font(.body)
                }
            }
            .modifier(SwitcherSelection(session: session, layout: metrics))
            .padding(.bottom, style == .grid ? 0 : 4)
        }
        .padding(metrics.inset)
        .frame(idealWidth: metrics.size.width, idealHeight: metrics.size.height, maxHeight: metrics.size.height)
        .workspaceGlass(appearance)
        .modifier(DetachedSearch(presentation: search.presentation, width: metrics.size.width, appearance: appearance,
                                 finish: .clear, didCollapse: { search.host?.finishCollapse() }) {
            WindowSwitcherSearch(session: session, query: session.query, columns: metrics.columns,
                                 grid: style == .grid, search: search)
        })
        .onExitCommand { session.cancel() }
    }

    private func result(_ row: WindowSwitcherRow, metrics: WindowSwitcherLayout) -> some View {
        WindowSwitcherButton(session: session, row: row, image: icon(row.id), thumbnails: thumbnails,
                             grid: style == .grid, width: metrics.cardWidth, height: metrics.rowHeight, scale: sizing.scale,
                             windowAction: row.canCloseOrMinimize ? windowAction : nil, windowMenu: windowMenu)
    }
}

/// Observe the highlight separately from the search field and list contents.
/// A repeat should not rebuild the inventory or look up every visible icon.
private struct SwitcherSelection: ViewModifier {
    let session: WindowSwitcherSession
    let layout: WindowSwitcherLayout
    @State private var position = ScrollPosition(edge: .top)
    @State private var viewport = CGRect.zero
    @Environment(\.accessibilityEnabled) private var accessibilityEnabled

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in
                let resized = viewport.height != rect.height
                viewport = rect
                if resized, let selection = session.selection { reveal(selection, in: rect) }
            }
            .onChange(of: session.selection, initial: true) { _, selection in
                guard !session.isFinished else { return }
                if let selection {
                    reveal(selection, in: viewport)
                    if accessibilityEnabled { AccessibilityNotification.Announcement(selection.row.accessibilityText).post() }
                } else if accessibilityEnabled {
                    AccessibilityNotification.Announcement(
                        session.results.isEmpty ? "No matching windows" : "No window selected"
                    ).post()
                }
            }
    }

    // Every row reserves its full height before its picture arrives. Scroll
    // just the clipped edge into view without searching the lazy stack by ID.
    private func reveal(_ selection: WindowSwitcherSession.Selection, in rect: CGRect) {
        guard !rect.isEmpty, !session.isFinished else { return }
        let rowHeight = layout.rowHeight
        let top = CGFloat(selection.index / layout.columns) * (rowHeight + layout.spacing)
        if top < rect.minY {
            position.scrollTo(y: top)
        } else if top + rowHeight > rect.maxY {
            position.scrollTo(y: top + rowHeight - rect.height)
        }
    }
}

private struct WindowSwitcherButton: View {
    let session: WindowSwitcherSession
    let row: WindowSwitcherRow
    let image: NSImage?
    let thumbnails: WindowThumbnails?

    let grid: Bool
    let width: CGFloat
    let height: CGFloat
    let scale: CGFloat
    let windowAction: ((WindowSwitcherAction, WindowID) -> Void)?
    let windowMenu: ((WindowID) -> Void)?
    var body: some View {
        WindowSwitcherCard(row: row, image: image, grid: grid, width: width, height: height, scale: scale,
            pictures: grid ? thumbnails?.hasTarget(row.id) == true : thumbnails != nil,
            loaded: !grid && thumbnails?.images[row.id] != nil,
            highlight: session.highlight(for: row.id), windowAction: windowAction, windowMenu: windowMenu,
            choose: { session.choose(row.id) },
            point: { session.point(to: row.id, at: NSEvent.mouseLocation) }) { radius, icon in
                if let thumbnails {
                    WindowThumbnail(id: row.id, session: thumbnails, fallback: icon, cornerRadius: radius)
                }
            }
    }
}

/// Settings supplies drawn pictures and local actions. Both surfaces use
/// the same captions, hover targets, highlight and keyboard selection.
struct WindowSwitcherCard<Picture: View>: View {
    let row: WindowSwitcherRow
    let image: NSImage?
    let grid: Bool
    let width: CGFloat
    let height: CGFloat
    let scale: CGFloat
    let pictures: Bool
    let loaded: Bool
    let highlight: WindowSwitcherSession.Highlight
    let windowAction: ((WindowSwitcherAction, WindowID) -> Void)?
    var windowMenu: ((WindowID) -> Void)? = nil
    let choose: () -> Void
    let point: () -> Void
    @ViewBuilder var picture: (CGFloat, Image) -> Picture
    @State private var hovered = false

    private var inset: CGFloat { 10 }
    private var footer: CGFloat { 34 }

    private var actions: WindowHoverActions.Placement {
        grid ? .grid(width: width, footer: footer, inset: inset) : .list
    }

    var body: some View {
        windowButton.modifier(WindowHoverActions(
            hovered: $hovered, id: row.id, label: row.accessibilityText,
            placement: actions,
            perform: windowAction, menu: windowMenu
        ))
        .onContinuousHover { phase in
            if case .active = phase { point() }
        }
    }

    private var windowButton: some View {
        Button(action: choose) {
            Group {
                if grid { tile } else { listRow }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(row.accessibilityText)
        .modifier(SwitcherHighlight(highlight: highlight, grid: grid))
    }

    private var appIcon: Image { image.map { Image(nsImage: $0) } ?? Image(systemName: "macwindow") }

    private var tile: some View {
        VStack(spacing: 7) {
            Group {
                if pictures {
                    picture(8, appIcon)
                } else {
                    appIcon.resizable().scaledToFit().frame(width: 52 * scale, height: 52 * scale)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            HStack(spacing: actions.reservedWidth == 0 ? 5 : 7) {
                if pictures {
                    let iconSize: CGFloat = actions.reservedWidth == 0 ? 26 : 32
                    appIcon.resizable().scaledToFit().frame(width: iconSize, height: iconSize)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(row.appName).font(.system(size: 15, weight: .semibold))
                    if let title = row.detail {
                        Text(title).font(.system(size: 12.5)).opacity(0.84)
                    }
                }
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

                Group {
                    if let destination = row.destination {
                        WindowDestinationLabel(destination: destination, alignment: .trailing)
                    } else {
                        Text(row.workspaceLabel.isEmpty ? "Here" : row.workspaceLabel)
                            .font(.callout.weight(.medium))
                    }
                }
                .truncationMode(.middle)
                .frame(maxWidth: min(96, max(72, width * 0.3)))
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 7)
                .padding(.vertical, row.destination?.display == nil ? 4 : 1)
                .background(.primary.opacity(0.10), in: RoundedRectangle.settings(7))
            }
            .padding(.horizontal, 2)
            .padding(.trailing, actionSpace)
            .frame(height: footer)
        }
        .padding(inset)
    }

    private var actionSpace: CGFloat {
        hovered ? actions.reservedWidth(closes: windowAction != nil, menu: windowMenu != nil) : 0
    }

    private var listRow: some View {
        let pictureWidth = min(88 * scale, max(32, width * 0.23))
        return HStack(spacing: 10) {
            if pictures {
                // Reserve the name's leading edge even before a picture arrives.
                HStack(spacing: 6) {
                    picture(5, appIcon)
                        .frame(width: pictureWidth, height: height - 10)
                    if loaded {
                        appIcon.resizable().scaledToFit().frame(width: 22, height: 22)
                    }
                }
                .frame(width: pictureWidth + 28)
            } else if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 32 * scale, height: 32 * scale)
            } else {
                Image(systemName: "macwindow").font(.title2).frame(width: 32 * scale, height: 32 * scale)
            }

            let names = width < 400 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                                    : AnyLayout(HStackLayout(spacing: 7))
            names {
                Text(row.appName).font(.body.weight(.semibold))
                if let title = row.detail {
                    Text(title).font(width < 400 ? .caption : .body).opacity(0.84).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let destination = row.destination {
                WindowDestinationLabel(destination: destination, alignment: .trailing)
                    .frame(maxWidth: min(120, width * 0.23), alignment: .trailing)
                    .fixedSize(horizontal: true, vertical: false)
            } else if !row.workspaceLabel.isEmpty {
                Text(row.workspaceLabel)
                    .font(.callout)
                    .truncationMode(.middle)
                    .frame(maxWidth: min(120, width * 0.23), alignment: .trailing)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.trailing, actionSpace)
    }
}

/// A display name must not push the desktop number out of a short row.
struct WindowDestinationLabel: View {
    let destination: WindowDestination
    var alignment: HorizontalAlignment = .leading

    var body: some View {
        VStack(alignment: alignment, spacing: 1) {
            ViewThatFits(in: .horizontal) {
                Text(destination.desktop + " ↗").font(.callout.weight(.medium)).fixedSize()
                Text(destination.desktop).font(.caption.weight(.medium)).truncationMode(.middle)
            }
            if let display = destination.display {
                Text(display).font(.caption).opacity(0.78)
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
    }
}

/// The footer keeps the destination beside its hover actions.
struct RemoteWindowCard: View {
    let image: Image
    let app: String
    let title: String?
    let destination: WindowDestination
    let hovered: Bool
    let footer: CGFloat
    var reservesMenu = false

    var body: some View {
        VStack(spacing: 0) {
            WindowCardLabel(icon: image, app: app, title: title, workspace: "")
                .minimumScaleFactor(0.9)
                .padding(.trailing, reservesMenu ? 24 : 0)
                .frame(maxHeight: .infinity)
            WindowDestinationLabel(destination: destination)
                .padding(.trailing, hovered ? WindowHoverActions.width : 0)
                .minimumScaleFactor(0.75)
                .opacity(0.86)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: footer)
        }
    }
}

/// The app identity sits below the picture so it never covers the document.
struct WindowCardLabel: View {
    let icon: Image?
    let app: String
    let title: String?
    let workspace: String
    var centered = false

    var body: some View {
        let detail = [title == app ? "" : title ?? "", workspace].filter { !$0.isEmpty }.joined(separator: " · ")
        HStack(spacing: 6) {
            if let icon {
                icon.resizable().scaledToFit().frame(width: 26, height: 26).accessibilityHidden(true)
            }
            VStack(alignment: centered ? .center : .leading, spacing: 1) {
                Text(app).font(.callout.weight(.semibold))
                if !detail.isEmpty {
                    Text(detail).font(.caption).opacity(0.86)
                }
            }
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
    }
}

/// Keep these controls beside the focus button, never inside it. Pointer
/// ownership is local to each card and independent of keyboard selection.
struct WindowHoverActions: ViewModifier {
    enum Placement: Equatable {
        case list, caption(inset: CGFloat), thumbnail(top: CGFloat, leading: CGFloat), compact

        // Leave room for an app icon, a readable title and a two-digit desktop.
        // Keep the entire caption free on narrow cards.
        static func grid(width: CGFloat, footer: CGFloat, inset: CGFloat) -> Self {
            width < 264 ? .thumbnail(top: inset, leading: inset + 10)
                : .caption(inset: inset + footer / 2)
        }

        static func dock(width: CGFloat, caption: CGFloat, compact: Bool) -> Self {
            if width < 216 { return .thumbnail(top: 10, leading: 4) }
            return compact ? .compact : .caption(inset: caption / 2)
        }

        /// Compact previews still draw a caption while their picture loads.
        var reservedWidth: CGFloat {
            if case .thumbnail = self { return 0 }
            return WindowHoverActions.width
        }

        /// A list row keeps all its buttons in one line. A card shows More over its picture.
        func reservedWidth(closes: Bool, menu: Bool) -> CGFloat {
            (closes ? reservedWidth : 0) + (menu && self == .list ? WindowHoverActions.target : 0)
        }

        var alignment: Alignment {
            switch self {
            case .thumbnail: .topLeading
            case .list: .trailing
            case .caption, .compact: .bottomTrailing
            }
        }

        var padding: EdgeInsets {
            switch self {
            case .thumbnail(let top, let leading): .init(top: top, leading: leading, bottom: 0, trailing: 0)
            case .list: .init(top: 0, leading: 0, bottom: 0, trailing: 8)
            case .caption(let inset): .init(top: 0, leading: 0, bottom: max(0, inset - WindowHoverActions.target / 2), trailing: 6)
            case .compact: .init(top: 0, leading: 0, bottom: 6, trailing: 6)
            }
        }
    }
    nonisolated private static let target: CGFloat = 28
    nonisolated static let width = 2 * target
    @Binding var hovered: Bool
    let id: WindowID
    let label: String
    let placement: Placement
    let perform: ((WindowSwitcherAction, WindowID) -> Void)?
    var menu: ((WindowID) -> Void)? = nil
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if let perform {
            controls(content
                .accessibilityAction(named: "Close window") { if enabled { perform(.close, id) } }
                .accessibilityAction(named: "Minimize window") { if enabled { perform(.minimize, id) } })
        } else if menu != nil {
            controls(content)
        } else {
            content
        }
    }

    // Keep the buttons mounted, but never let an invisible target
    // intercept the first click on a window.
    private func controls(_ card: some View) -> some View {
        card
            .overlay {
                if let menu { SecondaryClickCatcher { if enabled { menu(id) } } }
            }
            .overlay(alignment: placement.alignment) {
                HStack(spacing: 0) {
                    if let perform {
                        button(.close, title: "Close", perform: perform)
                        button(.minimize, title: "Minimize", perform: perform)
                    }
                    if let menu, placement == .list { more(menu, overPicture: false) }
                }
                .background {
                    if placement == .compact, perform != nil { Capsule().fill(.regularMaterial) }
                }
                .padding(placement.padding)
                .modifier(HoverControl(visible: hovered))
            }
            .overlay(alignment: .topTrailing) {
                if let menu, placement != .list {
                    more(menu, overPicture: true).padding(6).modifier(HoverControl(visible: hovered))
                }
            }
            .onHover { inside in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.095)) { hovered = inside }
            }
    }

    private struct HoverControl: ViewModifier {
        let visible: Bool
        func body(content: Content) -> some View {
            content.opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
        }
    }

    private func more(_ menu: @escaping (WindowID) -> Void, overPicture: Bool) -> some View {
        Button { menu(id) } label: {
            WindowMenuMark(overPicture: overPicture)
                .frame(width: Self.target, height: Self.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel("More actions for \(label)")
        .help("More actions for \(label)")
    }

    private func button(_ action: WindowSwitcherAction, title: String,
                        perform: @escaping (WindowSwitcherAction, WindowID) -> Void) -> some View {
        Button { perform(action, id) } label: {
            SwitcherActionMark(action: action)
                .shadow(color: .black.opacity(placement.alignment == .topLeading ? 0.28 : 0), radius: 1.5, y: 1)
                .frame(width: Self.target, height: Self.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel("\(title) \(label)")
        .help("\(title) \(label)")
    }
}

struct SwitcherActionMark: View {
    let action: WindowSwitcherAction
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let color = action == .close ? Color(red: 0.96, green: 0.15, blue: 0.17) : Color(white: 0.24)
        Circle()
            .fill(enabled ? color : Color(nsColor: .disabledControlTextColor))
            .overlay {
                // Both glyphs have the same center, weight and outer edge.
                Path { path in
                    path.move(to: CGPoint(x: 4, y: 7.5))
                    path.addLine(to: CGPoint(x: 11, y: 7.5))
                    if action == .close {
                        path.move(to: CGPoint(x: 7.5, y: 4))
                        path.addLine(to: CGPoint(x: 7.5, y: 11))
                    }
                }
                .stroke(.white, style: StrokeStyle(lineWidth: 1.45, lineCap: .round))
                .rotationEffect(.degrees(action == .close ? 45 : 0))
            }
            .overlay(Circle().strokeBorder(.white.opacity(contrast == .increased ? 1 : 0.66), lineWidth: 0.85))
            .frame(width: 15, height: 15)
            .accessibilityHidden(true)
    }
}

/// The same accent identifies a desktop and the selected switcher card.
/// Lists and accessibility appearances use the system selection colors.
struct SwitchingSelection: ViewModifier {
    enum Surface { case desktop, grid, list }
    let surface: Surface
    let selected: Bool
    let radius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    static func solid(_ surface: Surface, contrast: ColorSchemeContrast, reduceTransparency: Bool) -> Bool {
        surface == .list || contrast == .increased || reduceTransparency
    }

    func body(content: Content) -> some View {
        let solid = Self.solid(surface, contrast: contrast, reduceTransparency: reduceTransparency)
        let shape = RoundedRectangle.settings(radius)
        let fill = solid ? Color(nsColor: PickerText.selectionBackgroundColor) : Color.accentColor.opacity(0.28)
        let resting = solid ? Color.clear : Color.primary.opacity(surface == .grid ? 0.06 : 0.025)
        content
            .foregroundStyle(selected && solid ? Color(nsColor: PickerText.selectedLabelColor) : Color.primary)
            .background(selected ? fill : resting, in: shape)
            .overlay {
                if selected && !solid {
                    shape.strokeBorder(Color.accentColor, lineWidth: surface == .grid ? 3 : 2).allowsHitTesting(false)
                } else if !selected && surface == .desktop {
                    shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.7 : 0.32),
                                       lineWidth: contrast == .increased ? 1.5 : 1).allowsHitTesting(false)
                }
            }
    }
}

private struct SwitcherHighlight: ViewModifier {
    let highlight: WindowSwitcherSession.Highlight
    let grid: Bool

    func body(content: Content) -> some View {
        content
            .modifier(SwitchingSelection(surface: grid ? .grid : .list, selected: highlight.selected,
                                         radius: grid ? 18 : PopupGlass.innerRadius))
            .accessibilityAddTraits(highlight.selected ? .isSelected : [])
    }
}

private extension WindowSwitcherRow {
    var detail: String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == appName ? nil : trimmed
    }

    var accessibilityText: String {
        [appName, detail ?? "", workspaceLabel].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

@MainActor private final class SwitcherSearch {
    let presentation = DetachedSearchPresentation()
    weak var host: WindowSwitcherSearchHost?

    func toggle() {
        if presentation.isOpen { host?.collapse() }
        else { host?.focusSearch() }
    }
}

/// The browsing responder owns the arrows until the user starts editing.
/// Give the very first text event to AppKit so input methods and dead keys
/// follow the same path as the rest of the query.
private struct WindowSwitcherSearch: NSViewRepresentable {
    let session: WindowSwitcherSession
    let query: String
    let columns: Int
    let grid: Bool
    let search: SwitcherSearch
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func makeNSView(context: Context) -> WindowSwitcherSearchHost {
        let host = WindowSwitcherSearchHost(session: session, columns: columns, grid: grid)
        host.presentation = search.presentation
        search.host = host
        return host
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView host: WindowSwitcherSearchHost, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? host.field.fittingSize.width, height: proposal.height ?? PickerMaterial.searchHeight)
    }

    func updateNSView(_ host: WindowSwitcherSearchHost, context: Context) {
        host.session = session
        host.columns = columns
        let field = host.field
        field.fillOpacity = reduceTransparency || contrast == .increased ? 1 : 0
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        if field.stringValue != query { field.stringValue = query }
    }
}

@MainActor final class WindowSwitcherSearchHost: NSView, NSSearchFieldDelegate {
    let field: PickerSearchField
    var presentation = DetachedSearchPresentation()
    var session: WindowSwitcherSession
    var columns: Int

    init(session: WindowSwitcherSession, columns: Int, grid: Bool = false) {
        self.session = session
        self.columns = columns
        field = PickerSearchField(text: session.query, prompt: grid ? "Type to search" : "Search windows")
        super.init(frame: .zero)
        field.setAccessibilityLabel("Search windows")
        field.requestsInitialFocus = false
        field.onFocusChange = { [weak self] focused in
            if focused { self?.reveal() }
        }
        field.delegate = self
        field.frame = bounds
        field.autoresizingMask = [.width, .height]
        field.setAccessibilityHelp("Use the arrow keys to select a window. Press Return to switch or Escape to cancel.")
        addSubview(field)
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, window.initialFirstResponder !== self else { return }
        window.initialFirstResponder = self
        window.makeFirstResponder(self)
    }

    private func reveal() {
        guard !presentation.isOpen, !session.isFinished else { return }
        (window as? WorkspacePanel)?.setSearchExpanded(true, tracking: presentation)
        presentation.isOpen = true
    }

    @discardableResult func focusSearch() -> Bool {
        guard !session.isFinished, let window, field.currentEditor() != nil || window.makeFirstResponder(field) else {
            return false
        }
        reveal()
        return true
    }

    func collapse() {
        guard let window, presentation.isOpen, !session.isFinished, window.makeFirstResponder(self) else { return }
        presentation.isOpen = false
        session.search("")
    }

    func finishCollapse() {
        guard !presentation.isOpen else { return }
        (window as? WorkspacePanel)?.setSearchExpanded(false)
    }

    func navigate(with event: NSEvent) -> Bool {
        switch Int(event.keyCode) {
        case kVK_DownArrow: session.moveRow(.forward, columns: columns)
        case kVK_UpArrow: session.moveRow(.reverse, columns: columns)
        case kVK_RightArrow: session.move(.forward)
        case kVK_LeftArrow: session.move(.reverse)
        default: return false
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control]) else { super.keyDown(with: event); return }
        if navigate(with: event) { return }
        switch Int(event.keyCode) {
        case kVK_Tab: session.move(event.modifierFlags.contains(.shift) ? .reverse : .forward)
        case kVK_Return, kVK_ANSI_KeypadEnter: session.commit()
        case kVK_Escape: session.cancel()
        default:
            if !beginTyping(event) { super.keyDown(with: event) }
        }
    }

    @discardableResult func beginTyping(_ event: NSEvent) -> Bool {
        guard !event.modifierFlags.contains(.function), let characters = event.characters,
              characters.isEmpty || characters.rangeOfCharacter(from: .controlCharacters) == nil,
              focusSearch(), let editor = field.currentEditor() as? NSTextView else { return false }
        editor.keyDown(with: event)
        return true
    }

    func controlTextDidChange(_ notification: Notification) {
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        session.search(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.moveDown(_:)): session.moveRow(.forward, columns: columns)
        case #selector(NSResponder.moveUp(_:)): session.moveRow(.reverse, columns: columns)
        case #selector(NSResponder.insertTab(_:)): session.move(.forward)
        case #selector(NSResponder.insertBacktab(_:)): session.move(.reverse)
        case #selector(NSResponder.insertNewline(_:)): session.commit()
        case #selector(NSResponder.cancelOperation(_:)): session.cancel()
        default: return false
        }
        return true
    }
}
