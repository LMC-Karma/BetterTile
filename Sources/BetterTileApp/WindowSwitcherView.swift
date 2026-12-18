// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// Host on the shared popup glass in a key panel. Supply icons from the
/// same inventory as the rows. Rendering never queries running applications.
struct WindowSwitcherView: View {
    @State private var focused = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.controlActiveState) private var activeState
    let session: WindowSwitcherSession
    var thumbnails: WindowThumbnails? = nil
    var otherWindows: (() -> Void)? = nil
    var icon: (WindowID) -> NSImage? = { _ in nil }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                WindowSwitcherSearch(session: session, query: session.query, focused: $focused)
                    .frame(height: PickerMaterial.searchHeight)
                    .background {
                        // Let the panel glass show through the native editor.
                        RoundedRectangle.settings(PickerMaterial.controlRadius)
                            .fill(.white.opacity(scheme == .dark ? 0.10 : 0.42))
                            .overlay(RoundedRectangle.settings(PickerMaterial.controlRadius)
                                .strokeBorder(.primary.opacity(0.12), lineWidth: 1))
                            .allowsHitTesting(false)
                    }
                    .overlay {
                        if focused && activeState == .key {
                            RoundedRectangle.settings(PickerMaterial.controlRadius + 3)
                                .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                                .padding(-3)
                                .allowsHitTesting(false)
                        }
                    }
                if let otherWindows {
                    OtherWindowsButton(perform: otherWindows)
                        .frame(width: PickerMaterial.searchHeight, height: PickerMaterial.searchHeight)
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 4)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(session.results) { row in
                        WindowSwitcherButton(session: session, row: row, image: icon(row.id),
                                             thumbnails: thumbnails)
                    }
                }
            }
            .overlay {
                if session.results.isEmpty {
                    VStack(spacing: 10) {
                        Text(session.query.isEmpty ? "No windows to switch to" : "No matching windows")
                        if session.query.isEmpty, let otherWindows {
                            Button("Show Other Windows…", action: otherWindows)
                        }
                    }
                    .font(.body)
                }
            }
            .modifier(SwitcherSelection(session: session, rowHeight: WindowSwitcherButton.height(thumbnails)))
            // Leave 336 points in the standard panel for eight icon rows or seven previews.
            .padding(.bottom, 4)
        }
        .padding(8)
        .frame(idealWidth: 440, idealHeight: 396)
        .onExitCommand { session.cancel() }
    }
}

/// Observe the highlight separately from the search field and list contents.
/// A repeat should not rebuild the inventory or look up every visible icon.
private struct SwitcherSelection: ViewModifier {
    let session: WindowSwitcherSession
    let rowHeight: CGFloat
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
        let top = CGFloat(selection.index) * rowHeight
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

    static func height(_ thumbnails: WindowThumbnails?) -> CGFloat { thumbnails == nil ? 42 : 48 }

    var body: some View {
        Button {
            session.choose(row.id)
        } label: {
            HStack(spacing: 10) {
                if let thumbnails {
                    WindowThumbnail(id: row.id, session: thumbnails,
                                    fallback: image.map { Image(nsImage: $0) } ?? Image(systemName: "macwindow"))
                        .frame(width: 66, height: 38)
                } else if let image {
                    Image(nsImage: image).resizable().scaledToFit().frame(width: 32, height: 32)
                } else {
                    Image(systemName: "macwindow").font(.title2).frame(width: 32, height: 32)
                }

                HStack(spacing: 7) {
                    Text(row.appName).font(.body.weight(.medium))
                    if let title = row.detail {
                        Text(title).font(.body).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
                if !row.workspaceLabel.isEmpty {
                    Text(row.workspaceLabel)
                        .font(.callout)
                        .truncationMode(.middle)
                        .frame(maxWidth: 120, alignment: .trailing)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: Self.height(thumbnails))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(row.accessibilityText)
        .modifier(SwitcherHighlight(highlight: session.highlight(for: row.id)))
    }
}

private struct SwitcherHighlight: ViewModifier {
    let highlight: WindowSwitcherSession.Highlight

    func body(content: Content) -> some View {
        let selected = highlight.selected
        content
            .foregroundStyle(selected ? Color(nsColor: PickerText.selectedLabelColor) : Color.primary)
            .background(selected ? Color(nsColor: PickerText.selectionBackgroundColor) : .clear,
                        in: RoundedRectangle.settings(PopupGlass.innerRadius))
            .accessibilityAddTraits(selected ? .isSelected : [])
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

/// Keep the field editor active for type-to-search. Let the input method
/// handle commands while the user is composing text.
private struct WindowSwitcherSearch: NSViewRepresentable {
    let session: WindowSwitcherSession
    let query: String

    @Binding var focused: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func makeNSView(context: Context) -> PickerSearchField {
        let field = PickerSearchField(text: query, prompt: "Search windows")
        field.setAccessibilityHelp("Use the arrow keys to select a window. Press Return to switch or Escape to cancel.")
        field.onFocusChange = { value in DispatchQueue.main.async { focused = value } }
        field.delegate = context.coordinator
        return field
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: PickerSearchField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? field.fittingSize.width, height: proposal.height ?? PickerMaterial.searchHeight)
    }

    func updateNSView(_ field: PickerSearchField, context: Context) {
        field.fillOpacity = reduceTransparency || contrast == .increased ? 1 : 0
        context.coordinator.session = session
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        if field.stringValue != query { field.stringValue = query }
    }

    func makeCoordinator() -> Coordinator { Coordinator(session) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var session: WindowSwitcherSession

        init(_ session: WindowSwitcherSession) { self.session = session }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            session.search(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
                session.move(.forward)
            case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)):
                session.move(.reverse)
            case #selector(NSResponder.insertNewline(_:)):
                session.commit()
            case #selector(NSResponder.cancelOperation(_:)):
                session.cancel()
            default:
                return false
            }
            return true
        }
    }
}
