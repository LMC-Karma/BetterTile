// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI

/// Why a desktop shows no window. A blank picture alone could also mean that
/// something is still loading or broken.
enum DesktopVacancy: Equatable {
    case empty
    /// Nothing to see, but a hidden app can still have a window there.
    case noneVisible
    case minimized(Int)
    /// A window is there that BetterTile cannot read or does not draw.
    /// Never call this empty.
    case unreadable

    var title: String {
        switch self {
        case .empty: "No windows"
        case .noneVisible: "No visible windows"
        case .minimized(1): "1 minimized window"
        case let .minimized(count): "\(count) minimized windows"
        case .unreadable: "Can’t show its windows"
        }
    }

    /// A visit needs a window that is open on the desktop.
    var hasNothingToVisit: Bool { self != .unreadable }

    var symbol: String {
        switch self {
        case .empty, .noneVisible: "macwindow"
        case .minimized: "dock.arrow.down.rectangle"
        case .unreadable: "questionmark.square.dashed"
        }
    }
}

/// The strip retains only the shape of each desktop, never titles or pictures.
/// A fresh observation supplies verified window identities on a settled hover.
struct DesktopBarItem: Identifiable, Equatable {
    var id: NativeSpaceID { desktop.spaceID }
    let desktop: SavedLayoutDesktop
    let number: Int
    let name: String?
    var current: Bool
    let mode: LayoutMode?
    let screen: BTRect
    var frames: [BTRect]
    /// Set only when it is known. The bar knows an empty desktop from the
    /// last look at it, a preview from a fresh read.
    var vacancy: DesktopVacancy? = nil

    var title: String { name ?? "Desktop \(number)" }
    var label: String { name.map { "Desktop \(number), \($0)" } ?? title }
}

struct DesktopBarSnapshot: Equatable {
    let navigation: DesktopNavigation
    private(set) var items: [DesktopBarItem]

    /// The same bar with another number lit, to draw while a desktop change
    /// is still under way. `navigation` keeps the last confirmed state. The
    /// cells keep their widths until then. Nil when nothing changes.
    func arriving(at space: NativeSpaceID) -> DesktopBarSnapshot? {
        guard let target = items.firstIndex(where: { $0.desktop.spaceID == space }),
              let last = items.firstIndex(where: \.current), target != last else { return nil }
        var next = self
        next.items[last].current = false
        next.items[target].current = true
        return next
    }

    init?(display: DisplaySnapshot, observation: NativeDesktopObservation, bindings: WorkspaceBindings,
          sessions: [LayoutSession], thumbnails: Bool, emptyDesktops: Set<SavedLayoutDesktop> = []) {
        // Another display can report an active Space before its list arrives.
        // Never number that Space on two displays during a transfer.
        guard let navigation = DesktopNavigation(observation, display: display.id),
              observation.currentSpaceByDisplay.allSatisfy({
                  $0.key == display.id || !navigation.missionControlOrder.contains($0.value)
              }) else { return nil }
        self.navigation = navigation
        items = navigation.order.enumerated().map { index, space in
            let desktop = SavedLayoutDesktop(displayID: display.id, spaceID: space)
            let matches = sessions.filter { $0.displayID == display.id && $0.nativeSpaceID == space }
            let session = matches.count == 1 ? matches.first : nil
            var frames: [BTRect] = []
            if thumbnails, let session {
                let hidden = session.tabbedState?.hiddenWindowIDs ?? []
                // A miniature is a diagram of the last observed arrangement. It
                // cannot supply the target of a click or of a capture request.
                frames = session.lastObservedFrames.compactMap { id, frame in
                    guard !hidden.contains(id), session.windowIDs.contains(id) else { return nil }
                    return frame.intersection(display.frame)
                }.sorted { ($0.minY, $0.minX, $0.area) < ($1.minY, $1.minX, $1.area) }
            }
            let entry = bindings.entry(for: desktop)
            return DesktopBarItem(desktop: desktop, number: index + 1, name: entry?.customName,
                                  current: space == navigation.current, mode: session?.mode ?? entry?.defaultMode?.mode,
                                  screen: display.frame, frames: frames,
                                  vacancy: thumbnails && frames.isEmpty && emptyDesktops.contains(desktop) ? .empty : nil)
        }
    }
}

extension DesktopNavigation {
    /// Reject a removed, reordered or reassigned Space, even when the old
    /// desktop number still exists. A visit cannot become an Add operation.
    func destination(_ id: NativeSpaceID, in fresh: DesktopNavigation) -> NativeSpaceID? {
        guard fresh == self, id != fresh.current, fresh.order.contains(id) else { return nil }
        return id
    }
}

struct DesktopBar: View {
    let placement: DockCompanionPlacement
    let items: [DesktopBarItem]
    let visit: (NativeSpaceID) -> Void
    let open: (Bool) -> Void

    var navigation: DesktopBarNavigation?
    var requestKeyboard: (() -> Bool)?
    var finishKeyboard: (() -> Void)?
    @FocusState private var keyboard: Bool

    var body: some View {
        let metrics = placement.bar
        let horizontal = placement.edge == .bottom
        if metrics.cellLengths.isEmpty || metrics.count != items.count {
            DockCompanionControl(placement: placement, open: open)
                .foldingPiece(at: placement.toolsCenter)
        } else {
            let axis = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            let divider = min(metrics.wraps ? 24 : 36, max(16, (metrics.thickness * 0.44).rounded()))
            axis {
                strip(horizontal: horizontal)
                if metrics.overflows, let navigation {
                    let across = horizontal ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                    across {
                        arrow(navigation, forward: false, horizontal: horizontal)
                        arrow(navigation, forward: true, horizontal: horizontal)
                    }
                    .frame(width: horizontal ? metrics.navigationLength : nil,
                           height: horizontal ? nil : metrics.navigationLength)
                    .foldingPiece(at: center(along: metrics.stripLength + metrics.navigationLength / 2))
                }
                Rectangle().fill(.primary.opacity(0.22))
                    .frame(width: horizontal ? 1 : divider, height: horizontal ? divider : 1)
                    .frame(width: horizontal ? DesktopBarMetrics.separator : nil,
                           height: horizontal ? nil : DesktopBarMetrics.separator)
                    .foldingPiece(at: center(along: metrics.stripLength + metrics.navigationLength + DesktopBarMetrics.separator / 2))
                    .accessibilityHidden(true)
                DockCompanionControl(placement: placement, open: open)
                    .frame(width: horizontal ? metrics.toolsLength : nil,
                           height: horizontal ? nil : metrics.toolsLength)
                    .foldingPiece(at: placement.toolsCenter)
            }
            .padding(horizontal ? .horizontal : .vertical, DesktopBarMetrics.inset)
            .padding(horizontal ? .vertical : .horizontal, metrics.crossInset)
        }
    }

    /// A point past the leading inset, in screen coordinates.
    private func center(along: Double, across: Double? = nil) -> BTPoint {
        let body = placement.barContent
        let along = DesktopBarMetrics.inset + along
        let across = across.map { placement.bar.crossInset + $0 } ?? placement.bar.thickness / 2
        return placement.edge == .bottom ? BTPoint(x: body.minX + along, y: body.minY + across)
            : BTPoint(x: body.minX + across, y: body.minY + along)
    }

    private func strip(horizontal: Bool) -> some View {
        let metrics = placement.bar
        let viewport = navigation?.viewport ?? DesktopBarViewport(metrics)
        let hovered = navigation?.hovered
        let depth = metrics.thickness - 2 * metrics.crossInset
        return ZStack(alignment: .topLeading) {
            ForEach(viewport.cells) { slot in
                if items.indices.contains(slot.id) {
                    let item = items[slot.id]
                    let focused = keyboard && navigation?.selected == slot.id && slot.complete
                    cell(item, length: slot.length, focused: focused, stripHover: metrics.overflows ? hovered == slot.id : nil)
                        .overlay {
                            if focused {
                                RoundedRectangle(cornerRadius: 7).strokeBorder(.primary, lineWidth: 1.5)
                                    .allowsHitTesting(false)
                            }
                        }
                        .accessibilityLabel(item.label)
                        .accessibilityHint(item.current ? "Current desktop" : "Switch to this desktop")
                        .accessibilityAddTraits(item.current ? .isSelected : [])
                        .accessibilityHidden(!slot.complete)
                        .allowsHitTesting(slot.complete)
                        .foldingPiece(at: center(along: slot.along + slot.length / 2, across: slot.across + metrics.lineThickness / 2),
                                      replaced: item.current && slot.complete, fills: metrics.style == .thumbnails)
                        .offset(x: horizontal ? slot.along : slot.across, y: horizontal ? slot.across : slot.along)
                        .id(item.id)
                }
            }
        }
        .frame(width: horizontal ? metrics.stripLength : depth,
               height: horizontal ? depth : metrics.stripLength, alignment: .topLeading)
        // Only a scrolling strip shows part of a cell. Elsewhere, let a cell
        // cross this edge as the bar folds.
        .clipShape(Rectangle().inset(by: metrics.overflows && metrics.overflow == .scroll ? 0 : -24))
        .overlay {
            if metrics.overflows, let navigation {
                DesktopBarStripInput(navigation: navigation) { index in
                    guard items.indices.contains(index) else { return }
                    finishKeyboard?()
                    visit(items[index].id)
                }
                .accessibilityHidden(true)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): navigation.pointer = point
                    case .ended: navigation.pointer = nil
                    }
                }
                .onDisappear { navigation.pointer = nil }
            }
        }
        .focusable(metrics.overflows)
        .focusEffectDisabled()
        .focused($keyboard)
        .onChange(of: keyboard) { _, focused in
            // SwiftUI can focus the first focusable view when a hover panel
            // appears, even while another app has the keyboard.
            if !focused { navigation?.endKeyboard() }
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end, .pageUp, .pageDown,
                           .escape, .return]) { press in
            guard let navigation, press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
            switch press.key {
            case .escape: keyboard = false; finishKeyboard?()
            case .return:
                guard let index = navigation.selected, items.indices.contains(index),
                      navigation.viewport.cells.contains(where: { $0.id == index && $0.complete }) else { return .ignored }
                keyboard = false
                finishKeyboard?()
                visit(items[index].id)
            default: navigation.move(press.key)
            }
            return .handled
        }
    }

    private func arrow(_ navigation: DesktopBarNavigation, forward: Bool, horizontal: Bool) -> some View {
        let view = navigation.viewport
        let enabled = forward ? view.canGoForward : view.canGoBack
        let name = horizontal ? (forward ? "right" : "left") : (forward ? "down" : "up")
        let title = (forward ? "Next " : "Previous ") + (view.mode == .pages ? "page" : "desktops")
        let range = view.cells.filter(\.complete)
        let position = view.mode == .pages
            ? "Page \(Int(view.position) + 1) of \(view.last + 1)"
            : "Desktops \((range.first?.id ?? 0) + 1) to \((range.last?.id ?? 0) + 1) of \(view.metrics.count)"
        return Button {
            let accepts = requestKeyboard?() ?? true
            navigation.step(forward, usingKeyboard: accepts)
            keyboard = accepts
        } label: {
            Image(systemName: "chevron." + name).font(.callout.weight(.semibold))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(DockButtonStyle.tool(in: view.metrics))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.38)
        .accessibilityLabel(title)
        .accessibilityValue(position)
        .help(title + ". " + position + ". Use the arrow keys to browse and Return to switch.")
    }

    /// Keep the number centered in the hit region while the Dock grows.
    /// Two wrapped rows share the thickness but never share a highlight.
    nonisolated static func numberHighlight(length: Double, lineThickness: Double, horizontal: Bool) -> CGSize {
        // Only the named current desktop needs a wider background.
        let side = min(length - 4, lineThickness - 2, max(24, (lineThickness * 0.56).rounded()), 32)
        let along = length > 44 ? length - 4 : max(20, side)
        let across = length > 44 ? min(lineThickness - 2, 36) : side
        return CGSize(width: horizontal ? along : across, height: horizontal ? across : along)
    }

    private func cell(_ item: DesktopBarItem, length: Double, focused: Bool, stripHover: Bool?) -> some View {
        let metrics = placement.bar
        let miniature = metrics.style == .thumbnails
        let horizontal = placement.edge == .bottom
        let cell = DesktopBarCell(metrics: metrics, horizontal: horizontal, length: length)
        return Button { visit(item.id) } label: {
            DesktopBarCellLabel(item: item, cell: cell)
                .frame(width: horizontal ? length : metrics.lineThickness, height: horizontal ? metrics.lineThickness : length)
                .contentShape(Rectangle())
        }
        .buttonStyle(DockButtonStyle(radius: cell.radius, highlightSize: cell.highlight, current: item.current || (focused && !miniature),
                                     desktop: miniature, stripHover: stripHover))
    }
}

/// The highlight and type size of one desktop. The fold starts from the
/// same values, so the number leaves its cell without a jump.
struct DesktopBarCell {
    let metrics: DesktopBarMetrics
    let horizontal: Bool
    let length: Double
    /// The middle of the cell in screen coordinates.
    var center = BTPoint(x: 0, y: 0)

    var miniature: Bool { metrics.style == .thumbnails }

    var highlight: CGSize {
        guard miniature else {
            return DesktopBar.numberHighlight(length: length, lineThickness: metrics.lineThickness, horizontal: horizontal)
        }
        let along = length - 4
        let across = min(metrics.lineThickness - 2, 36, max(24, (metrics.lineThickness * 0.78).rounded()))
        return CGSize(width: horizontal ? along : across, height: horizontal ? across : along)
    }

    /// The miniature stays inside the cell's outline on every edge.
    var diagram: CGSize {
        CGSize(width: min(46, highlight.width - 4), height: min(32, highlight.height - 4))
    }

    var radius: Double { min(highlight.width, highlight.height) * (miniature ? 0.28 : 0.36) }

    var fontSize: Double {
        max(12, min(metrics.wraps ? 15 : 19, (highlight.width * 0.61).rounded(), (highlight.height * 0.63).rounded()))
    }

    /// Only the wide cell has room for a name. The current desktop can be in
    /// another cell until its change is confirmed or the pointer leaves.
    func name(of item: DesktopBarItem) -> String? {
        item.current && metrics.showsName && length == metrics.cellLengths.max() ? item.name : nil
    }

    func showsOnlyNumber(_ item: DesktopBarItem) -> Bool {
        !miniature && name(of: item) == nil
    }
}

struct DesktopBarCellLabel: View {
    let item: DesktopBarItem
    let cell: DesktopBarCell
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let miniature = cell.miniature
        let size = cell.highlight
        // A number alone means that this desktop was not seen yet.
        let empty = item.frames.isEmpty && item.vacancy == .empty
        // A tall cell has room for the number under the mark.
        let stacked = empty && size.height >= 40 && size.height > size.width
        let plain = item.frames.isEmpty && (!empty || stacked)
        HStack(spacing: 5) {
            if miniature {
                DesktopDiagram(screen: item.screen, frames: item.frames, small: true, inBar: true)
                    .frame(width: cell.diagram.width, height: cell.diagram.height)
                    .overlay {
                        if empty { EmptyDesktopMark(cell: size).offset(y: stacked ? -8 : 0) }
                    }
                    .overlay(alignment: plain ? .center : .bottomTrailing) {
                        Text(String(item.number))
                            .font(.system(size: plain ? 12 : 10, weight: .bold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .padding(.horizontal, plain ? 0 : 3)
                            .foregroundStyle(plain ? AnyShapeStyle(.foreground) : AnyShapeStyle(Color.white))
                            .background {
                                if !plain {
                                    Capsule().fill(item.current ? Color(nsColor: PickerText.selectionBackgroundColor)
                                                   : Color(white: 0.15))
                                }
                            }
                            .offset(y: stacked ? 9 : 0)
                    }
            } else {
                Text(String(item.number))
                    .font(.system(size: cell.fontSize, weight: item.current ? .bold : .semibold, design: .rounded))
                    .monospacedDigit()
                    .shadow(color: scheme == .dark && contrast != .increased && !reduceTransparency
                        ? .black.opacity(0.4) : .clear, radius: 1, y: 0.8)
                    .lineLimit(1).minimumScaleFactor(0.8).layoutPriority(1)
                if let name = cell.name(of: item) {
                    Text(name).font(SettingsFont.control.weight(.medium)).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .padding(.horizontal, miniature ? 2 : cell.name(of: item) != nil ? 6 : 1)
        .frame(width: size.width, height: size.height)
    }
}

/// The place where a window would be, in a miniature that has none. It stays
/// inside the cell, so it works in a bar of any size on any edge.
private struct EmptyDesktopMark: View {
    let cell: CGSize

    var body: some View {
        let width = max(12, min(24, cell.width - 12)), height = max(9, min(16, cell.height - 12, width * 0.72))
        // A small square cell has its number in the corner.
        let small = max(cell.width, cell.height) < 40
        RoundedRectangle(cornerRadius: 3)
            .strokeBorder(.primary.opacity(0.55), style: StrokeStyle(lineWidth: 1.2, dash: [3, 2.2]))
            .frame(width: width, height: height)
            .offset(x: small ? -3 : 0, y: small ? -3 : 0)
    }
}

struct DesktopDiagram: View {
    let screen: BTRect
    let frames: [BTRect]
    var small = false
    var inBar = false
    var icons: [NSImage?] = []
    var labels: [String] = []
    var vacancies: [BTRect] = []
    var windowIDs: [WindowID] = []
    var thumbnails: WindowThumbnails?

    var body: some View {
        GeometryReader { proxy in
            if let map = DesktopPreviewGeometry(display: screen, canvas: .init(width: proxy.size.width, height: proxy.size.height)) {
                let background = map.displayFrame
                if !inBar {
                    RoundedRectangle(cornerRadius: small ? 4 : 10)
                        .fill(.primary.opacity(0.09))
                        .overlay(RoundedRectangle(cornerRadius: small ? 4 : 10).strokeBorder(.primary.opacity(0.26)))
                        .frame(width: background.size.width, height: background.size.height)
                        .position(x: background.midX, y: background.midY)
                }
                ForEach(vacancies.indices, id: \.self) { index in
                    if let rect = map.frame(for: vacancies[index]) {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(.primary.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                            .frame(width: max(1, rect.size.width - 4), height: max(1, rect.size.height - 4))
                            .position(x: rect.midX, y: rect.midY)
                    }
                }
                // Back to front, with the most recent window at the top.
                ForEach(frames.indices.reversed(), id: \.self) { index in
                    if let rect = map.frame(for: frames[index]) {
                        pane(index, frame: rect)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func pane(_ index: Int, frame: BTRect) -> some View {
        let shape = RoundedRectangle(cornerRadius: small ? 2.5 : 6)
        let width = max(1, frame.size.width - (small ? 1.5 : 3))
        let height = max(1, frame.size.height - (small ? 1.5 : 3))
        let side = min(width, height)
        return ZStack {
            shape.fill(.primary.opacity(inBar ? 0.12 : small ? 0.60 : 0.16))
            if !small, side >= 12 {
                if let thumbnails, windowIDs.indices.contains(index), let image = thumbnails.images[windowIDs[index]] {
                    Image(nsImage: image).resizable().scaledToFill()
                        .transition(.latePicture)
                } else {
                    VStack(spacing: 4) {
                        if icons.indices.contains(index), let icon = icons[index] {
                            Image(nsImage: icon).resizable().scaledToFit().frame(width: min(side * 0.7, 34))
                        } else {
                            Image(systemName: "macwindow").font(.system(size: min(side * 0.6, 18)))
                        }
                        if labels.indices.contains(index), side >= 64 {
                            Text(labels[index]).font(.callout.weight(.medium)).lineLimit(1)
                                .truncationMode(.middle).padding(.horizontal, 4)
                        }
                    }
                    .transition(.pictureFallback)
                }
            }
        }
        .frame(width: width, height: height)
        .animation(.latePicture, value: windowIDs.indices.contains(index) && thumbnails?.images[windowIDs[index]] != nil)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.28), lineWidth: small ? 0.5 : 1))
        .position(x: frame.midX, y: frame.midY)
    }
}

/// Stands on the empty screen in place of its windows.
private struct DesktopVacancyLabel: View {
    let vacancy: DesktopVacancy

    var body: some View {
        VStack(spacing: 7) {
            Image(systemName: vacancy.symbol).font(.system(size: 26, weight: .light))
            Text(vacancy.title).font(.callout.weight(.medium))
        }
        .foregroundStyle(.primary.opacity(0.68))
        .lineLimit(1)
        .accessibilityHidden(true)
    }
}

/// A desktop hover is a single destination. Never focus one of its drawn panes.
struct DesktopPreviewCard: View {
    let item: DesktopBarItem
    let ids: [WindowID]
    let icons: [NSImage?]
    let thumbnails: WindowThumbnails?
    let visit: () -> Void
    static let height: CGFloat = 222

    private var vacancy: DesktopVacancy? { ids.isEmpty ? item.vacancy ?? .unreadable : nil }

    var body: some View {
        Button(action: visit) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Text("\(item.number)").font(.callout.weight(.semibold))
                        .frame(width: 23, height: 23).background(.tint, in: Circle()).foregroundStyle(.white)
                    Text(item.title).font(SettingsFont.itemTitle).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let mode = item.mode { Text(mode.title).font(.callout) }
                }
                DesktopDiagram(screen: item.screen, frames: item.frames, icons: icons, windowIDs: ids, thumbnails: thumbnails)
                    .overlay { if let vacancy { DesktopVacancyLabel(vacancy: vacancy) } }
                HStack {
                    if vacancy == nil { Text(ids.count == 1 ? "1 window" : "\(ids.count) windows") }
                    Spacer()
                    Text(item.current ? "Current desktop" : vacancy?.hasNothingToVisit == true ? "Switch with macOS" : "Click to switch")
                        .fontWeight(.medium)
                }.font(.callout)
            }
            .padding(14)
            .frame(height: Self.height)
            .contentShape(RoundedRectangle(cornerRadius: DetachedSearchGeometry.radius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.label + (vacancy.map { ", " + $0.title } ?? "") + (item.current ? ", current desktop" : vacancy?.hasNothingToVisit == true ? ", switch with macOS" : ", switch to desktop"))
        .onAppear { for id in ids { thumbnails?.show(id, visible: true) } }
        .onDisappear { for id in ids { thumbnails?.show(id, visible: false) } }
    }
}

/// Scope metadata and image requests to verified members of this one desktop.
struct DesktopPreviewContent {
    let item: DesktopBarItem
    let members: [WindowInventory.Row]

    init?(_ target: NativeSpaceID, bar: DesktopBarSnapshot, source: WorkspaceObservation,
          hiddenApps: () -> Bool = { false }) {
        guard let observation = source.desktop,
              DesktopNavigation(observation, display: bar.navigation.display) == bar.navigation,
              var item = bar.items.first(where: { $0.id == target }) else { return nil }
        let windows = Dictionary(source.windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var frames: [BTRect] = []
        var members: [WindowInventory.Row] = []
        for row in source.inventory.rows {
            guard row.location == (item.current ? .visible : .remote), row.displayID == item.desktop.displayID,
                  row.spaces == [target], !row.isHiddenTab, !row.isMinimized, !row.isHidden, !row.isFullScreen,
                  let window = windows[row.id], window.processIdentifier == row.processIdentifier,
                  window.bundleIdentifier == row.bundleIdentifier,
                  let frame = item.screen.intersection(window.frame) else { continue }
            frames.append(frame)
            members.append(row)
        }
        item.frames = frames
        item.vacancy = members.isEmpty
            ? Self.vacancy(of: item, desktop: observation, source: source, hiddenApps: hiddenApps) : nil
        self.item = item
        self.members = members
    }

    /// No window can be drawn. Say why, and only as much as the read proves.
    /// The picker rows leave out minimized windows and ignored apps, so look
    /// at every window of the read.
    private static func vacancy(of item: DesktopBarItem, desktop: NativeDesktopObservation,
                                source: WorkspaceObservation, hiddenApps: () -> Bool) -> DesktopVacancy {
        let target = item.id, membership = desktop.windowMembership
        let read = Set(source.windows.map(\.id)), unread = source.unreadApplications
        let here = source.windows.filter { window in
            if let spaces = membership[window.id], !spaces.isEmpty { return spaces.contains(target) }
            return item.current && !window.isMinimized && window.displayID == item.desktop.displayID
        }
        guard !unread.contains(""), !item.current || unread.isEmpty,
              !source.unresolvedPickerSpaces.values.contains(target),
              !membership.contains(where: { $0.value.contains(target) && !read.contains($0.key) }),
              here.allSatisfy(\.isMinimized) else { return .unreadable }
        guard here.isEmpty else { return .minimized(here.count) }
        // A minimized window without a known desktop could belong here.
        let lost = source.windows.contains { $0.isMinimized && membership[$0.id]?.isEmpty != false }
        // An offscreen window that macOS puts on no desktop proves nothing.
        // Apps keep closed windows like that. One that is on this desktop and
        // could not be read is in `unresolvedPickerSpaces` above.
        return lost || hiddenApps() ? .noneVisible : .empty
    }
}

/// A live session can be offered as a destination. Names, default files and
/// similar window positions alone never establish a link to a Saved Layout.
struct DesktopLayoutRoutes: Equatable {
    struct Destination: Equatable {
        let desktop: SavedLayoutDesktop
        let origin: SavedLayoutDesktop
        let session: DesktopSessionID
        let number: Int
        let name: String

        var label: String { name.isEmpty ? "Desktop \(number)" : name }
    }

    let target: SavedLayoutDesktop
    let navigation: DesktopNavigation?
    private(set) var destinations: [String: [Destination]] = [:]

    init?(display: DisplayID, observation: NativeDesktopObservation, bindings: WorkspaceBindings,
          sessions: [LayoutSession], file: (LayoutSession) -> String?) {
        guard let current = observation.currentSpace(on: display),
              observation.allowsAutomaticLayout(on: display) else { return nil }
        target = .init(displayID: display, spaceID: current)
        navigation = DesktopNavigation(observation, display: display)
        let others = Set(sessions.map(\.displayID)).subtracting([display]).sorted()
        for id in [display] + others {
            guard let proof = id == display ? navigation : DesktopNavigation(observation, display: id),
                  observation.allowsAutomaticLayout(on: id) else { continue }
            let origin = SavedLayoutDesktop(displayID: id, spaceID: proof.current)
            let owners = Dictionary(grouping: sessions.filter { $0.displayID == id }, by: \.nativeSpaceID)
            for (index, space) in proof.order.enumerated() {
                guard let matches = owners[space], matches.count == 1, let owner = matches.first,
                      !owner.automaticWritesSuspended, let layout = file(owner) else { continue }
                let desktop = SavedLayoutDesktop(displayID: id, spaceID: space)
                let entry = bindings.entry(for: desktop)
                destinations[layout, default: []].append(.init(desktop: desktop, origin: origin, session: owner.id,
                                                               number: index + 1, name: entry?.name ?? ""))
            }
        }
    }

    func stillMatches(_ file: String, _ live: Self) -> Bool {
        target == live.target && navigation == live.navigation && destinations[file] == live.destinations[file]
    }

    @MainActor func prompt(for layout: SavedLayoutActionEntry,
                           screenName: (DisplayID) -> String? = { _ in nil }) -> WorkspacePrompt? {
        guard let choices = destinations[layout.file], let first = choices.first else { return nil }
        let displays = Set(choices.map(\.desktop.displayID) + [target.displayID]).sorted()
        func displayName(_ id: DisplayID) -> String {
            let label = screenName(id)
            let name = label ?? "Display"
            guard label == nil || displays.contains(where: { $0 != id && screenName($0) == name })
            else { return name }
            return "\(name) \((displays.firstIndex(of: id) ?? 0) + 1)"
        }
        let multiple = choices.count > 1
        let here = first.desktop == target
        let visible = first.desktop == first.origin
        let detail: String
        let action: String
        if multiple {
            detail = "Choose where to resume your work. You can also review the layout on this desktop."
            action = "Resume"
        } else if here {
            detail = "This layout is already in use here. Keep your changes or review the saved positions before reapplying."
            action = "Keep Windows"
        } else {
            let display = first.desktop.displayID
            let whereTo = first.label + (display == target.displayID ? "" : " on " + displayName(display))
            detail = "This layout is in use on \(whereTo). Return to its windows or review the layout on this desktop."
            action = visible ? "Focus Window" : "Go to Desktop"
        }
        let prompt = WorkspacePrompt("Resume “\(layout.name)”?", detail: detail,
                                     icon: "rectangle.3.group", action: action)
        if multiple {
            prompt.choices = choices.map { choice in
                let location = choice.desktop == target ? "Here" : (displays.count == 1 ? "" : displayName(choice.desktop.displayID))
                let suffix = location.isEmpty ? "" : "  ·  " + location
                return .init(title: choice.name.isEmpty ? layout.name : choice.name, detail: "Desktop \(choice.number)" + suffix)
            }
            prompt.selection = choices.firstIndex(where: { $0.desktop == target }) ?? 0
        }
        prompt.alternative = choices.contains(where: { $0.desktop == target }) ? "Reapply Here…" : "Apply Here…"
        return prompt
    }
}

extension SavedLayoutPreview {
    /// Match the actual plan, including fallback apps and extra tabs. A window
    /// already in place has no write, so its observed frame is the target.
    var reviewedWindows: [WindowSnapshot]? {
        guard let review else { return nil }
        let plan = review.plan
        var ids = Set(plan.assignments.values)
        for (id, destination) in plan.extras {
            switch destination {
            case .addedAsPane, .tab: ids.insert(id)
            case .floating, .untouched: break
            }
        }
        guard Set(review.transfers.keys).isSubset(of: ids) else { return nil }
        let frames = Dictionary(plan.placements.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { _, new in new })
        var result: [WindowSnapshot] = []
        for var window in windows where ids.remove(window.id) != nil {
            if let frame = frames[window.id] { window.frame = frame }
            result.append(window)
        }
        return ids.isEmpty ? result : nil
    }

    /// A missing tab shares its pane with the other tabs. Only mark a pane
    /// empty when every position in that pane is vacant.
    var vacantFrames: [BTRect] {
        guard let workArea, let plan = review?.plan, !plan.emptySlots.isEmpty else { return [] }
        let empty = Set(plan.emptySlots)
        var frames = (document.windows + document.floats).compactMap {
            empty.contains($0.slot) ? $0.rect.frame(in: workArea) : nil
        }
        // The actual fit includes each app's minimum size and this display's
        // pane gaps. The editor canvas uses a different reference resolution.
        let fitted: BentoLayoutState
        switch plan.targetSession {
        case .manual: return frames
        case .bento(let layout): fitted = layout
        case .tabbed(let tabs): fitted = tabs.layout
        }
        frames.append(contentsOf: fitted.vacantFrames(in: workArea).values.sorted {
            ($0.minY, $0.minX) < ($1.minY, $1.minX)
        })
        return frames
    }

    var slotsToOpen: [SavedLayoutSlot] {
        guard let review else { return [] }
        let empty = Set(review.plan.emptySlots)
        return rows.compactMap {
            guard empty.contains($0.id), case .empty = $0.status else { return nil }
            return $0.slot
        }
    }

    /// Resolve each icon once before drawing. The diagram and the disclosure
    /// below it use the same proposed windows that Apply will revalidate.
    @MainActor func confirmation(screenName: (DisplayID) -> String? = { _ in nil }, canOpenApps: Bool = false) -> WorkspacePrompt? {
        guard let review, let workArea, let arranged = reviewedWindows else { return nil }
        let screen = screenName(review.desktop.displayID) ?? "this display"
        let verb = arranged.count == 1 ? "Arrange 1 window" : "Arrange \(arranged.count) windows"
        var detail = arranged.isEmpty ? "No windows match on \(screen)." : "\(verb) on the current desktop of \(screen)."
        if !review.plan.emptySlots.isEmpty {
            let n = review.plan.emptySlots.count
            detail += n == 1 ? " One position will stay empty." : " \(n) positions will stay empty."
        }
        let prompt = WorkspacePrompt("Apply “\(document.name)” here?", detail: detail,
            icon: "rectangle.split.2x1", action: "Apply Here")
        if canOpenApps { prompt.alternative = "Open Apps…" }
        prompt.canSubmit = !arranged.isEmpty || !review.plan.isEmpty || document.keepForNewWindows
        let labels = arranged.map { windowNames[$0.id] ?? "Window" }
        var byApp: [String: NSImage?] = [:]
        let icons = arranged.map { window -> NSImage? in
            guard let bundle = window.bundleIdentifier else { return nil }
            if let cached = byApp[bundle] { return cached }
            let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
            byApp[bundle] = .some(icon)
            return icon
        }
        var details = arranged.compactMap { window -> String? in
            guard let source = review.transfers[window.id]?.source else { return nil }
            return "\(windowNames[window.id] ?? "A window") will move from \(screenName(source.displayID) ?? "another display")."
        }
        if case let .tabbed(state) = review.plan.targetSession {
            for pane in state.panes where pane.tabs.count > 1 {
                let apps = pane.tabs.map { windowNames[$0] ?? "Window" }
                details.append("Tabs in one pane · " + apps.joined(separator: ", "))
            }
        }
        let empty = Set(review.plan.emptySlots)
        for row in rows where empty.contains(row.id) {
            switch row.status {
            case .onAnotherDesktop: details.append("\(row.appName) is on another desktop.")
            case .notInstalled: details.append("A preferred app is not installed.")
            case .empty: details.append("\(row.appName) · No matching window")
            case .matched, .severalWindows: break
            }
        }
        let messages = details
        let gaps = vacantFrames
        prompt.accessory = AnyView(VStack(alignment: .leading, spacing: 10) {
            DesktopDiagram(screen: workArea, frames: arranged.map(\.frame), icons: icons, labels: labels, vacancies: gaps)
                .frame(maxWidth: .infinity).frame(height: 180)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(labels.joined(separator: ", "))
            if !messages.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(messages.indices, id: \.self) { index in
                            Text(messages[index])
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: CGFloat(min(3, messages.count) * 28))
            }
        })
        return prompt
    }
}
