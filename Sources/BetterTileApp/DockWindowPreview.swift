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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pageCount: Int { layout.pageCount }
    private var current: Int { page ?? 0 }
    private var horizontal: Bool { layout.axis == .horizontal }

    var body: some View {
        VStack(spacing: Layout.spacing) {
            header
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
        }
        .padding(Layout.inset)
        .frame(width: layout.frame.size.width, height: layout.frame.size.height)
    }

    private var header: some View {
        HStack(spacing: 5) {
            if let window = windows.first {
                window.image.resizable().scaledToFit().frame(width: 21, height: 21).accessibilityHidden(true)
                Text(window.app).font(.headline).lineLimit(1).truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            if pageCount > 1 {
                arrow(forward: false)
                Text("\(current + 1)/\(pageCount)").font(.caption.monospacedDigit()).fixedSize()
                    .accessibilityLabel("Page \(current + 1) of \(pageCount)")
                arrow(forward: true)
            }
            if let otherWindows {
                OtherWindowsButton(perform: otherWindows).frame(width: 24, height: 24)
            }
        }
        .padding(.horizontal, 5)
        .frame(height: Layout.header)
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
                    VStack(spacing: 0) {
                        Group {
                            if let thumbnails {
                                WindowThumbnail(id: window.id, session: thumbnails, fallback: window.image)
                            } else {
                                window.image.resizable().scaledToFit().frame(width: 42, height: 42)
                            }
                        }
                        .padding(.top, 5)
                        .frame(height: layout.pictureHeight)
                        HStack(spacing: 6) {
                            Text(window.name).font(.callout.weight(.medium))
                            if !window.workspace.isEmpty {
                                Text(window.workspace).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .lineLimit(1).truncationMode(.middle)
                        .frame(height: Layout.caption)
                    }
                    .padding(.horizontal, 6)
                    .frame(width: layout.cardWidth)
                    .contentShape(Rectangle())
                }
                .buttonStyle(DockButtonStyle(radius: 12))
                .accessibilityLabel("Focus \(window.label)")
                .help(window.label)
            }
        }
        .frame(width: layout.frame.size.width - 2 * Layout.inset,
               height: layout.frame.size.height - 2 * Layout.inset - Layout.header - Layout.spacing)
    }
}
