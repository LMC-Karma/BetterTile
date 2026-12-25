// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import SwiftUI

/// A nonactivating preview of one Dock app. One strip of whole cards keeps
/// every target still while its picture loads. Only cards in the strip's
/// viewport request pictures. The header names the app once and shows the
/// position in the strip when more windows exist than fit.
struct DockWindowPreview: View {
    typealias Layout = DockWindowPreviewLayout
    let layout: Layout
    let windows: [DockCompanionDrawer.Window]
    let thumbnails: WindowThumbnails?
    var requestKeyboard: (() -> Bool)? = nil
    var otherWindows: (() -> Void)? = nil
    var windowAction: ((WindowSwitcherAction, WindowID) -> Void)? = nil
    var windowMenu: ((WindowID) -> Void)? = nil
    let focus: (WindowID) -> Void
    /// The first card in view. Trackpad scrolling and the arrows both set it.
    @State private var leading: WindowID?
    @State private var selected: WindowID?
    @State private var scrollingByHand = false
    @FocusState private var keyboardFocus: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var horizontal: Bool { layout.axis == .horizontal }
    private var entries: ArraySlice<DockCompanionDrawer.Window> { windows.prefix(layout.count) }
    private var start: Int {
        layout.start(leading.flatMap { id in entries.firstIndex { $0.id == id } } ?? 0)
    }

    private var selection: Int? {
        guard let selected else { return nil }
        return layout.visibleSelection(entries.firstIndex { $0.id == selected }, from: start)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: layout.spacing) {
            header.frame(height: Layout.headerHeight)
            strip
        }
        .padding(layout.inset)
        .frame(width: layout.frame.size.width, height: layout.frame.size.height, alignment: .topLeading)
        // Arrow keys work once the panel is key. The panel never takes
        // focus from the active app on hover.
        .focusable()
        .focused($keyboardFocus)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end, .pageUp, .pageDown,
                           .return, .space]) { press in handle(press.key) }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 4) {
            if let app = appIdentity {
                let identity = ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        app.image.resizable().scaledToFit().frame(width: 18, height: 18).accessibilityHidden(true)
                        Text(app.name).font(.callout.weight(.semibold)).lineLimit(1)
                    }
                    Text(app.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                }
                if requestKeyboard != nil {
                    Button { beginBrowsing(at: start) } label: { identity.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(app.name)
                        .help("Browse \(app.name) windows with the arrow keys")
                } else {
                    identity.help(app.name)
                }
            }
            Spacer(minLength: 4)
            if layout.overflows {
                HStack(spacing: 2) {
                    arrow(forward: false)
                    Text(position).font(.caption.monospacedDigit()).lineLimit(1).fixedSize()
                    arrow(forward: true)
                }
            }
            if let otherWindows {
                OtherWindowsButton(perform: otherWindows)
                    .frame(width: 24, height: 24)
                    .background(.regularMaterial, in: Circle())
            }
        }
    }

    /// Name the app once. A restore entry carries the minimized state in
    /// its app line, so prefer an open window.
    private var appIdentity: (name: String, image: Image)? {
        guard let window = entries.first(where: { !$0.isRestore }) ?? entries.first, !window.app.isEmpty else { return nil }
        let name = window.isRestore ? window.app.components(separatedBy: " · ").first ?? window.app : window.app
        return (name, window.image)
    }

    private var position: String {
        let visible = layout.visibleRange(from: start)
        let shown = visible.count == 1 ? "\(visible.lowerBound + 1)" : "\(visible.lowerBound + 1)–\(visible.upperBound)"
        return "\(shown) of \(layout.count)"
    }

    private func arrow(forward: Bool) -> some View {
        let enabled = layout.canScroll(forward: forward, from: start)
        let symbol = horizontal ? (forward ? "right" : "left") : (forward ? "down" : "up")
        let title = forward ? "Next windows" : "Previous windows"
        return Button {
            let next = layout.start(paging: forward, from: start)
            scroll(to: next)
            beginBrowsing(at: next)
        } label: {
            Image(systemName: "chevron." + symbol).font(.callout.weight(.semibold))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(DockButtonStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(title)
        .help(title)
    }

    // MARK: Strip

    private var strip: some View {
        ScrollView(horizontal ? .horizontal : .vertical) {
            if horizontal {
                LazyHStack(spacing: layout.spacing) { cards(entries) }.scrollTargetLayout()
            } else {
                LazyVStack(spacing: layout.spacing) { cards(entries) }.scrollTargetLayout()
            }
        }
        // The header shows the position. Snap to whole cards so the strip
        // never rests on a partial window.
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
        .scrollPosition(id: $leading, anchor: horizontal ? .leading : .top)
        .onScrollPhaseChange { _, phase in
            scrollingByHand = phase == .interacting || phase == .decelerating
            if phase == .idle, selection == nil { selected = nil }
        }
        .onChange(of: start) {
            if scrollingByHand, selection == nil { selected = nil }
        }
        .frame(width: layout.strip.size.width, height: layout.strip.size.height)
    }

    /// The cards in view from `start`, without a scroll view. Tests use it
    /// because an offscreen scroll view can omit its accessibility children.
    func cards(from start: Int) -> some View {
        let range = layout.visibleRange(from: start).clamped(to: entries.indices)
        let stack = horizontal ? AnyLayout(HStackLayout(spacing: layout.spacing))
            : AnyLayout(VStackLayout(spacing: layout.spacing))
        return stack { cards(entries[range]) }
            .frame(width: layout.strip.size.width, height: layout.strip.size.height, alignment: .topLeading)
    }

    private func cards(_ slice: ArraySlice<DockCompanionDrawer.Window>) -> some View {
        ForEach(slice) { window in
            let chosen = keyboardFocus && window.id == selected && selection != nil
            Group {
                if window.isRestore {
                    DockRestoreCard(window: window, layout: layout, focus: focus)
                } else {
                    DockPreviewCard(window: window, layout: layout, thumbnails: thumbnails,
                                    action: window.canCloseOrMinimize ? windowAction : nil, menu: windowMenu, focus: focus)
                }
            }
            .overlay {
                if chosen {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false)
                }
            }
        }
    }

    // MARK: Keyboard

    private func beginBrowsing(at index: Int) {
        guard entries.indices.contains(index), requestKeyboard?() == true else { return }
        selected = entries[index].id
        keyboardFocus = true
    }

    private func handle(_ key: KeyEquivalent) -> KeyPress.Result {
        guard layout.count > 0 else { return .ignored }
        if key == .return || key == .space {
            guard !scrollingByHand, let index = selection else { return .handled }
            focus(entries[index].id)
            return .handled
        }
        let move: Layout.Move? = switch key {
        case .leftArrow: horizontal ? .previous : nil
        case .rightArrow: horizontal ? .next : nil
        case .upArrow: horizontal ? nil : .previous
        case .downArrow: horizontal ? nil : .next
        case .pageUp: .previousPage
        case .pageDown: .nextPage
        case .home: .first
        case .end: .last
        default: nil
        }
        guard let move else { return .ignored }
        let next = layout.select(move, from: selection, start: start)
        guard entries.indices.contains(next) else { return .ignored }
        selected = entries[next].id
        scroll(to: layout.start(revealing: next, from: start))
        return .handled
    }

    private func scroll(to first: Int) {
        let first = layout.start(first)
        guard first != start, entries.indices.contains(first) else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { leading = entries[first].id }
    }
}

extension DockCompanionDrawer.Window {
    /// Matches the Window Switcher: the destination, the workspace name, or Here.
    var desktopTag: String {
        if let destination { return destination.desktop + " ↗" }
        return workspace.isEmpty ? "Here" : workspace
    }
}

private struct DockDesktopTag: View {
    let text: String
    let maxWidth: CGFloat

    var body: some View {
        WidthCap(width: maxWidth) {
            Text(text)
                .font(.caption.weight(.medium))
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}

/// Limits a view's width without making it fill that width. A short desktop
/// name leaves the rest of the caption to the window title.
private struct WidthCap: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let offered = min(proposal.width ?? width, width)
        return subviews.first?.sizeThatFits(ProposedViewSize(width: offered, height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The window title once, then its desktop. The header carries the app name.
private struct DockPreviewCaption: View {
    let window: DockCompanionDrawer.Window
    let width: CGFloat

    var body: some View {
        HStack(spacing: 6) {
            Text(window.name)
                .font(.callout.weight(.semibold))
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            DockDesktopTag(text: window.desktopTag, maxWidth: width * 0.48).layoutPriority(1)
        }
        .padding(.horizontal, 6)
    }
}

private struct DockPreviewCard: View {
    let window: DockCompanionDrawer.Window
    let layout: DockWindowPreviewLayout
    let thumbnails: WindowThumbnails?
    let action: ((WindowSwitcherAction, WindowID) -> Void)?
    let menu: ((WindowID) -> Void)?
    let focus: (WindowID) -> Void
    var body: some View {
        DockWindowCard(window: window, layout: layout, loaded: thumbnails?.images[window.id] != nil,
                       action: action, menu: menu, focus: focus) { picture }
    }

    @ViewBuilder private var picture: some View {
        if let thumbnails {
            // Keep the request alive during loading or permission loss.
            // The caption shows the desktop, so the picture stays clear.
            WindowThumbnail(id: window.id, session: thumbnails, fallback: window.image, cornerRadius: 10)
        } else {
            let side = (40 * layout.scale).rounded()
            window.image.resizable().scaledToFit()
                .frame(width: side, height: side)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)
        }
    }
}

/// The actual-size sample uses the same card with a drawn picture.
struct DockWindowCard<Picture: View>: View {
    let window: DockCompanionDrawer.Window
    let layout: DockWindowPreviewLayout
    let loaded: Bool
    let action: ((WindowSwitcherAction, WindowID) -> Void)?
    var menu: ((WindowID) -> Void)? = nil
    let focus: (WindowID) -> Void
    @ViewBuilder var picture: () -> Picture
    @State private var hovered = false

    var body: some View {
        // Compact shows only the picture. It keeps the caption until the
        // picture arrives so the window stays identifiable.
        let compact = layout.labelHeight == 0
        let caption = layout.labelHeight > 0 ? layout.labelHeight : DockWindowPreviewLayout.captionHeight
        // A late picture must not move a hovered close or minimize button.
        let placement = WindowHoverActions.Placement.dock(width: layout.cardWidth, caption: caption, compact: compact)
        let actions = hovered && action != nil ? placement.reservedWidth : 0
        return Button { focus(window.id) } label: {
            VStack(spacing: 0) {
                picture()
                    .padding([.horizontal, .top], 4)
                    .padding(.bottom, compact ? 4 : 0)
                    .frame(width: layout.cardWidth, height: layout.pictureHeight)
                    .overlay(alignment: .bottomLeading) {
                        if compact && loaded {
                            DockDesktopTag(text: window.desktopTag, maxWidth: min(layout.cardWidth * 0.6, layout.cardWidth - 78))
                                .padding(8)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if compact && !loaded {
                            DockPreviewCaption(window: window, width: layout.cardWidth - actions)
                                .padding(.trailing, actions).frame(height: caption)
                        }
                    }
                if !compact {
                    DockPreviewCaption(window: window, width: layout.cardWidth - actions)
                        .padding(.trailing, actions).frame(height: caption)
                }
            }
            .frame(width: layout.cardWidth, height: layout.cardHeight)
            // Compact swaps the caption for a tag. Fade with the picture.
            .animation(.latePicture, value: loaded)
            .contentShape(Rectangle())
        }
        .buttonStyle(DockButtonStyle(radius: 12))
        .accessibilityLabel("Focus \(window.label)")
        .help(window.label)
        .modifier(WindowHoverActions(hovered: $hovered, id: window.id, label: window.label,
            placement: placement, perform: action, menu: menu))
    }
}

private struct DockRestoreCard: View {
    let window: DockCompanionDrawer.Window
    let layout: DockWindowPreviewLayout
    let focus: (WindowID) -> Void

    var body: some View {
        let side = (32 * max(1, layout.scale)).rounded()
        Button { focus(window.id) } label: {
            VStack(spacing: 3) {
                window.image.resizable().scaledToFit()
                    .frame(width: side, height: side)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.forward.circle.fill")
                            .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
                    }
                Text(window.name).font(.callout.weight(.semibold))
                Text(window.app).font(.caption).foregroundStyle(.primary.opacity(0.86))
            }
            .lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, 8)
            .frame(width: layout.cardWidth, height: layout.cardHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(DockButtonStyle(radius: 12))
        .accessibilityLabel(window.label)
        .help(window.label)
    }
}
