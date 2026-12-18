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
                Button { focus(window.id) } label: {
                    preview(window)
                        .frame(width: layout.cardWidth, height: layout.pictureHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(DockButtonStyle(radius: 12))
                .accessibilityLabel("Focus \(window.label)")
                .help(window.label)
            }
        }
        .frame(width: layout.frame.size.width - 2 * Layout.inset,
               height: layout.frame.size.height - 2 * Layout.inset - layout.footer)
    }

    /// Keep the image view mounted through permission changes. The fallback
    /// identifies each window even when capture is unavailable or still loading.
    private func preview(_ window: DockCompanionDrawer.Window) -> some View {
        let hasPicture = thumbnails?.images[window.id] != nil
        return VStack(spacing: 0) {
            if let thumbnails {
                WindowThumbnail(id: window.id, session: thumbnails, fallback: window.image, cornerRadius: 12)
            } else {
                window.image.resizable().scaledToFit().frame(width: 42, height: 42)
            }
            if !hasPicture {
                HStack(spacing: 5) {
                    Text(window.name).font(.callout.weight(.medium))
                    if !window.workspace.isEmpty {
                        Text(window.workspace).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 6)
                .frame(height: 26)
            }
        }
    }
}
