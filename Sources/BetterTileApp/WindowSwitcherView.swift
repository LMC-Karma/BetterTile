// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import Carbon.HIToolbox
import SwiftUI

enum WindowSwitcherStyle: String, CaseIterable { case list, grid }

/// Size from the unfiltered inventory. Typing and image delivery must never
/// move the search field or change which window is under the pointer.
struct WindowSwitcherLayout {
    let columns: Int
    let rowHeight: CGFloat
    let size: NSSize

    init(style: WindowSwitcherStyle, count: Int, pictures: Bool, availableWidth: CGFloat = .infinity,
         availableHeight: CGFloat = .infinity, sizing: SwitchingSize = .medium) {
        let scale = sizing.scale
        func height(_ rows: Int, _ row: CGFloat) -> CGFloat {
            let fitting = (1...rows).last { CGFloat($0) * row + 60 <= availableHeight } ?? 1
            return min(availableHeight, CGFloat(fitting) * row + 60)
        }
        if style == .list {
            columns = 1
            rowHeight = ((pictures ? 64 : 42) * scale).rounded()
            let rows = min(pictures ? 7 : 8, max(count, 2))
            size = NSSize(width: min(availableWidth, ((pictures ? 500 : 440) * scale).rounded()),
                          height: height(rows, rowHeight))
            return
        }
        let limit = min(max(1, count), pictures ? 5 : 6)
        let minimum: CGFloat = ((pictures ? 142 : 106) * scale).rounded()
        let capacity = (1...limit).last { CGFloat($0) * minimum + 16 <= availableWidth } ?? 1
        // Balance short grids so six pictures form two rows of three.
        let rows = max(1, (count + capacity - 1) / capacity)
        columns = max(1, (count + rows - 1) / rows)
        rowHeight = ((pictures ? 168 : 112) * scale).rounded()
        let width = max(308, CGFloat(columns) * ((pictures ? 202 : 138) * scale).rounded() + 16)
        size = NSSize(width: min(availableWidth, width), height: height(min(3, rows), rowHeight))
    }
}

/// Host on the shared popup glass in a key panel. Supply icons from the
/// same inventory as the rows. Rendering never queries running applications.
struct WindowSwitcherView: View {
    @State private var focused = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.controlActiveState) private var activeState
    let session: WindowSwitcherSession
    var style: WindowSwitcherStyle = .list
    var sizing: SwitchingSize = .medium
    var availableWidth: CGFloat = .infinity
    var availableHeight: CGFloat = .infinity
    var thumbnails: WindowThumbnails? = nil
    var otherWindows: (() -> Void)? = nil
    var windowAction: ((WindowSwitcherAction, WindowID) -> Void)? = nil
    var icon: (WindowID) -> NSImage? = { _ in nil }

    var layout: WindowSwitcherLayout {
        .init(style: style, count: session.windowCount, pictures: thumbnails != nil,
              availableWidth: availableWidth, availableHeight: availableHeight, sizing: sizing)
    }

    var body: some View {
        let metrics = layout
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                WindowSwitcherSearch(session: session, query: session.query, columns: metrics.columns, focused: $focused)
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
                if style == .grid {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: metrics.columns),
                              spacing: 0) { results(metrics) }
                } else {
                    LazyVStack(spacing: 0) { results(metrics) }
                }
            }
            .overlay {
                if session.results.isEmpty {
                    VStack(spacing: 10) {
                        Text(session.query.isEmpty ? "No windows to switch to" : "No matching windows")
                        if session.query.isEmpty, let otherWindows {
                            Button("Window Actions and Settings…", action: otherWindows)
                        }
                    }
                    .font(.body)
                }
            }
            .modifier(SwitcherSelection(session: session, layout: metrics))
            .padding(.bottom, 4)
        }
        .padding(8)
        .frame(idealWidth: metrics.size.width, idealHeight: metrics.size.height)
        .onExitCommand { session.cancel() }
    }

    private func results(_ layout: WindowSwitcherLayout) -> some View {
        ForEach(session.results) { row in
            WindowSwitcherButton(session: session, row: row, image: icon(row.id), thumbnails: thumbnails,
                                 grid: style == .grid, height: layout.rowHeight, scale: sizing.scale,
                                 windowAction: row.canCloseOrMinimize ? windowAction : nil)
        }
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
        let top = CGFloat(selection.index / layout.columns) * rowHeight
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
    let height: CGFloat
    let scale: CGFloat
    let windowAction: ((WindowSwitcherAction, WindowID) -> Void)?
    @State private var hovered = false

    private static let inset: CGFloat = 9
    private static let footer: CGFloat = 32

    var body: some View {
        windowButton.modifier(WindowHoverActions(
            hovered: $hovered, id: row.id, label: row.accessibilityText,
            placement: grid ? .caption(inset: Self.inset + Self.footer / 2) : .list,
            perform: windowAction
        ))
        .onContinuousHover { phase in
            if case .active = phase { session.point(to: row.id, at: NSEvent.mouseLocation) }
        }
    }

    private var actionSpace: CGFloat { hovered ? WindowHoverActions.width : 0 }

    private var windowButton: some View {
        Button {
            session.choose(row.id)
        } label: {
            Group {
                if grid, let destination = row.destination, thumbnails?.hasTarget(row.id) != true {
                    RemoteWindowCard(image: appIcon, app: row.appName, title: row.detail,
                                     destination: destination, hovered: hovered, footer: Self.footer)
                        .padding(Self.inset)
                } else if grid { tile } else { listRow }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(row.accessibilityText)
        .modifier(SwitcherHighlight(highlight: session.highlight(for: row.id), grid: grid))
    }

    private var appIcon: Image { image.map { Image(nsImage: $0) } ?? Image(systemName: "macwindow") }

    private var tile: some View {
        let picture = thumbnails?.images[row.id] != nil
        return VStack(spacing: 6) {
            Group {
                if let thumbnails {
                    WindowThumbnail(id: row.id, session: thumbnails, fallback: appIcon, cornerRadius: 8, destination: row.destination)
                } else {
                    appIcon.resizable().scaledToFit().frame(width: 52 * scale, height: 52 * scale)
                }
            }
            .frame(height: height - Self.footer - 2 * Self.inset - 6)

            WindowCardLabel(icon: picture ? appIcon : nil, app: row.appName, title: row.detail,
                            workspace: row.destination?.display ?? (row.destination == nil ? row.workspaceLabel : ""),
                            centered: !picture && !hovered)
                .padding(.horizontal, 2)
                .padding(.trailing, actionSpace)
                .frame(height: Self.footer)
        }
        .padding(.horizontal, Self.inset)
    }

    private var listRow: some View {
        HStack(spacing: 10) {
            if let thumbnails {
                // Reserve the name's leading edge even before a picture arrives.
                HStack(spacing: 6) {
                    WindowThumbnail(id: row.id, session: thumbnails, fallback: appIcon)
                        .frame(width: 88 * scale, height: height - 10)
                    if thumbnails.images[row.id] != nil {
                        appIcon.resizable().scaledToFit().frame(width: 22, height: 22)
                    }
                }
                .frame(width: 88 * scale + 28)
            } else if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 32 * scale, height: 32 * scale)
            } else {
                Image(systemName: "macwindow").font(.title2).frame(width: 32 * scale, height: 32 * scale)
            }

            HStack(spacing: 7) {
                Text(row.appName).font(.body.weight(.semibold))
                if let title = row.detail {
                    Text(title).font(.body).opacity(0.84).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            if let destination = row.destination {
                WindowDestinationLabel(destination: destination, alignment: .trailing)
                    .frame(maxWidth: 120, alignment: .trailing)
                    .fixedSize(horizontal: true, vertical: false)
            } else if !row.workspaceLabel.isEmpty {
                Text(row.workspaceLabel)
                    .font(.callout)
                    .truncationMode(.middle)
                    .frame(maxWidth: 120, alignment: .trailing)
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

/// Without a picture, keep the icon, app and title together and put
/// the two actions beside the desktop name.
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
                .minimumScaleFactor(0.75)
                .opacity(0.86)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, hovered ? WindowHoverActions.width : 0)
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
    enum Placement { case list, caption(inset: CGFloat), picture }
    static let width: CGFloat = 48
    @Binding var hovered: Bool
    let id: WindowID
    let label: String
    let placement: Placement
    let perform: ((WindowSwitcherAction, WindowID) -> Void)?

    private var bottom: CGFloat? {
        switch placement {
        case .list: nil
        case .caption(let inset): inset - 12
        case .picture: 6
        }
    }

    func body(content: Content) -> some View {
        if let perform {
            content
                .accessibilityAction(named: "Close window") { perform(.close, id) }
                .accessibilityAction(named: "Minimize window") { perform(.minimize, id) }
                .overlay(alignment: bottom == nil ? .trailing : .bottomTrailing) {
                    if hovered {
                        HStack(spacing: 0) {
                            button(.close, title: "Close", perform: perform)
                            button(.minimize, title: "Minimize", perform: perform)
                        }
                        .background {
                            if case .picture = placement { Capsule().fill(.regularMaterial) }
                        }
                        .padding(.trailing, bottom == nil ? 8 : 6)
                        .padding(.bottom, bottom ?? 0)
                    }
                }
                .onHover { hovered = $0 }
        } else {
            content
        }
    }

    private func button(_ action: WindowSwitcherAction, title: String,
                        perform: @escaping (WindowSwitcherAction, WindowID) -> Void) -> some View {
        Button { perform(action, id) } label: {
            SwitcherActionMark(action: action)
                .frame(width: 24, height: 24)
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

    var body: some View {
        Image(systemName: action == .close ? "xmark" : "minus")
            .font(.system(size: 8, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: 15, height: 15)
            .background(action == .close ? Color(red: 0.97, green: 0.10, blue: 0.12) : Color(white: 0.16),
                        in: Circle())
            .accessibilityHidden(true)
    }
}

private struct SwitcherHighlight: ViewModifier {
    let highlight: WindowSwitcherSession.Highlight
    let grid: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let selected = highlight.selected
        let outline = grid && contrast != .increased && !reduceTransparency
        let shape = RoundedRectangle.settings(grid ? 14 : PopupGlass.innerRadius)
        let fill = outline ? Color.accentColor.opacity(0.28) : Color(nsColor: PickerText.selectionBackgroundColor)
        content
            .foregroundStyle(selected && !outline ? Color(nsColor: PickerText.selectedLabelColor) : Color.primary)
            .background(selected ? fill : .clear, in: shape)
            .overlay {
                if selected && outline {
                    shape.strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false)
                }
            }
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

/// The browsing responder owns the arrows until the user starts editing.
/// Give the very first text event to AppKit so input methods and dead keys
/// follow the same path as the rest of the query.
private struct WindowSwitcherSearch: NSViewRepresentable {
    let session: WindowSwitcherSession
    let query: String
    let columns: Int
    @Binding var focused: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func makeNSView(context: Context) -> WindowSwitcherSearchHost {
        let host = WindowSwitcherSearchHost(session: session, columns: columns)
        host.field.onFocusChange = { value in DispatchQueue.main.async { focused = value } }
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
    var session: WindowSwitcherSession
    var columns: Int

    init(session: WindowSwitcherSession, columns: Int) {
        self.session = session
        self.columns = columns
        field = PickerSearchField(text: session.query, prompt: "Search windows")
        super.init(frame: .zero)
        field.requestsInitialFocus = false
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
              let window, (field.currentEditor() != nil || window.makeFirstResponder(field)),
              let editor = field.currentEditor() as? NSTextView else { return false }
        editor.keyDown(with: event)
        return true
    }

    func controlTextDidChange(_ notification: Notification) {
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
