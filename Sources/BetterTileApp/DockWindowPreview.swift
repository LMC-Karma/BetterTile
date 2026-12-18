// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import SwiftUI

/// A nonactivating preview of one Dock app. Pages keep every target still
/// while its picture loads. Only windows in the viewport request pictures.
struct DockWindowPreview: View {
    typealias Layout = DockWindowPreviewLayout
    let layout: Layout
    let windows: [DockCompanionDrawer.Window]
    let thumbnails: WindowThumbnails?
    var otherWindows: (() -> Void)? = nil
    var windowAction: ((WindowSwitcherAction, WindowID) -> Void)? = nil
    let focus: (WindowID) -> Void
    @State private var page: Int? = 0
    @State private var hovering = false
    @Environment(\.accessibilityEnabled) private var accessibilityEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pageCount: Int { layout.pageCount }
    private var current: Int { page ?? 0 }
    private var horizontal: Bool { layout.axis == .horizontal }

    var body: some View {
        VStack(spacing: Layout.spacing) {
            ScrollView(horizontal ? .horizontal : .vertical) {
                if horizontal {
                    LazyHStack(spacing: 0) { pages }.scrollTargetLayout()
                } else {
                    LazyVStack(spacing: 0) { pages }.scrollTargetLayout()
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $page)
            if pageCount > 1 {
                HStack(spacing: 6) {
                    arrow(forward: false)
                    Text("\(current + 1)/\(pageCount)").font(.caption.monospacedDigit()).fixedSize()
                        .accessibilityLabel("Page \(current + 1) of \(pageCount)")
                    arrow(forward: true)
                }
                .frame(height: Layout.pager)
            }
        }
        .padding(Layout.inset)
        .frame(width: layout.frame.size.width, height: layout.frame.size.height)
        .overlay(alignment: pageCount > 1 ? .bottomTrailing : .topTrailing) {
            if let otherWindows, pageCount > 1 || hovering || accessibilityEnabled {
                OtherWindowsButton(perform: otherWindows)
                    .frame(width: 24, height: 24)
                    .background(.regularMaterial, in: Circle())
                    .padding(pageCount > 1 ? Layout.inset : Layout.inset + 4)
            }
        }
        .onHover { hovering = $0 }
    }

    private func arrow(forward: Bool) -> some View {
        let next = current + (forward ? 1 : -1)
        let symbol = horizontal ? (forward ? "right" : "left") : (forward ? "down" : "up")
        return Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { page = next }
        } label: {
            Image(systemName: "chevron." + symbol).font(.callout.weight(.semibold))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(DockButtonStyle())
        .disabled(!(0..<pageCount).contains(next))
        .opacity((0..<pageCount).contains(next) ? 1 : 0.4)
        .accessibilityLabel(forward ? "Next windows" : "Previous windows")
    }

    private var pages: some View {
        ForEach(0..<pageCount, id: \.self) { index in cards(page: index) }
    }

    func cards(page: Int) -> some View {
        let stack = horizontal ? AnyLayout(HStackLayout(spacing: Layout.spacing))
                               : AnyLayout(VStackLayout(spacing: Layout.spacing))
        return stack {
            ForEach(windows[layout.indices(on: page)]) { window in
                DockPreviewCard(window: window, layout: layout, thumbnails: thumbnails,
                                action: window.canCloseOrMinimize ? windowAction : nil, focus: focus)
            }
        }
        .frame(width: layout.frame.size.width - 2 * Layout.inset,
               height: layout.frame.size.height - 2 * Layout.inset - layout.footer)
    }
}

private struct DockPreviewCard: View {
    let window: DockCompanionDrawer.Window
    let layout: DockWindowPreviewLayout
    let thumbnails: WindowThumbnails?
    let action: ((WindowSwitcherAction, WindowID) -> Void)?
    let focus: (WindowID) -> Void
    @State private var hovered = false

    var body: some View {
        let picture = thumbnails?.images[window.id] != nil
        let compact = layout.style == .compact && picture
        let locationOnly = window.destination != nil && thumbnails?.hasTarget(window.id) != true
        let caption: CGFloat = layout.labelHeight > 0 ? layout.labelHeight : 34
        return Button { focus(window.id) } label: {
            VStack(spacing: 0) {
                if locationOnly, let destination = window.destination {
                    RemoteWindowCard(image: window.image, app: window.app, title: window.name,
                                     destination: destination, hovered: hovered, footer: caption, reservesMenu: true)
                        .padding(.horizontal, 8)
                } else if let thumbnails {
                    // Keep the request alive during loading or permission loss.
                    WindowThumbnail(id: window.id, session: thumbnails, fallback: window.image, cornerRadius: 12,
                                    destination: compact ? nil : window.destination)
                        .frame(height: compact ? layout.cardHeight : layout.cardHeight - caption)
                } else {
                    window.image.resizable().scaledToFit()
                        .frame(width: 40, height: 40)
                        .frame(height: layout.cardHeight - caption)
                }
                if !compact, !locationOnly {
                    WindowCardLabel(icon: picture ? window.image : nil, app: window.app, title: window.name,
                                    workspace: window.destination?.display ?? (window.destination == nil ? window.workspace : ""),
                                    centered: !picture && !hovered)
                        .padding(.horizontal, 6)
                        .padding(.trailing, hovered ? WindowHoverActions.width : 0)
                        .frame(height: caption)
                }
            }
            .frame(width: layout.cardWidth, height: layout.cardHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(DockButtonStyle(radius: 12))
        .accessibilityLabel("Focus \(window.label)")
        .help(window.label)
        .modifier(WindowHoverActions(hovered: $hovered, id: window.id, label: window.label,
            placement: compact ? .picture : .caption(inset: caption / 2), perform: action))
    }
}
