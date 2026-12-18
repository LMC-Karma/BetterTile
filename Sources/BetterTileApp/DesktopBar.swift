// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI

/// The strip retains only the shape of each desktop, never titles or pictures.
/// A fresh observation supplies verified window identities on a settled hover.
struct DesktopBarItem: Identifiable, Equatable {
    var id: NativeSpaceID { desktop.spaceID }
    let desktop: SavedLayoutDesktop
    let number: Int
    let name: String?
    let current: Bool
    let mode: LayoutMode?
    let screen: BTRect
    var frames: [BTRect]

    var title: String { name ?? "Desktop \(number)" }
    var label: String { name.map { "Desktop \(number), \($0)" } ?? title }
}

struct DesktopBarSnapshot: Equatable {
    let navigation: DesktopNavigation
    let items: [DesktopBarItem]

    init?(display: DisplaySnapshot, observation: NativeDesktopObservation, bindings: WorkspaceBindings,
          sessions: [LayoutSession], thumbnails: Bool) {
        guard let navigation = DesktopNavigation(observation, display: display.id) else { return nil }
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
            return DesktopBarItem(desktop: desktop, number: index + 1, name: bindings.entry(for: desktop)?.name,
                                  current: space == navigation.current, mode: session?.mode,
                                  screen: display.frame, frames: frames)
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
    @State private var hovered: NativeSpaceID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let metrics = placement.bar
        let horizontal = placement.edge == .bottom
        if metrics.cellLengths.isEmpty || metrics.cellLengths.count != items.count {
            DockCompanionControl(placement: placement, open: open)
        } else {
            let axis = horizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            let lines = horizontal ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
            let cells = Array(items.enumerated())
            axis {
                lines {
                    line(cells.prefix(metrics.cellsPerLine), along: axis, horizontal: horizontal)
                    if metrics.wraps {
                        line(cells.dropFirst(metrics.cellsPerLine), along: axis, horizontal: horizontal)
                    }
                }
                Rectangle().fill(.primary.opacity(0.22))
                    .frame(width: horizontal ? 1 : 20, height: horizontal ? 20 : 1)
                    .frame(width: horizontal ? DesktopBarMetrics.separator : nil,
                           height: horizontal ? nil : DesktopBarMetrics.separator)
                    .accessibilityHidden(true)
                DockCompanionControl(placement: placement, open: open)
                    .frame(width: horizontal ? metrics.toolsLength : nil,
                           height: horizontal ? nil : metrics.toolsLength)
            }
            .padding(horizontal ? .horizontal : .vertical, DesktopBarMetrics.inset)
            .padding(horizontal ? .vertical : .horizontal, metrics.crossInset)
        }
    }

    private func line(_ cells: ArraySlice<(offset: Int, element: DesktopBarItem)>, along axis: AnyLayout,
                      horizontal: Bool) -> some View {
        let metrics = placement.bar
        return axis {
            ForEach(cells, id: \.element.id) { index, item in
                let length = metrics.cellLengths[index]
                let selected = hovered == item.id
                Button { visit(item.id) } label: {
                    cell(item, metrics: metrics, selected: selected, length: length)
                        .frame(width: horizontal ? length : metrics.lineThickness,
                               height: horizontal ? metrics.lineThickness : length)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { over in
                    if over { hovered = item.id }
                    else if selected { hovered = nil }
                }
                .accessibilityLabel(item.label)
                .accessibilityHint(item.current ? "Current desktop" : "Switch to this desktop")
                .accessibilityAddTraits(item.current ? .isSelected : [])
            }
        }
    }

    private func cell(_ item: DesktopBarItem, metrics: DesktopBarMetrics, selected: Bool, length: Double) -> some View {
        let miniature = metrics.style == .thumbnails
        let horizontal = placement.edge == .bottom
        let width = horizontal ? length : metrics.lineThickness
        let height = horizontal ? metrics.lineThickness : length
        let along = length - 4
        let maximum = miniature ? 36 : min(36, along)
        let across = min(metrics.lineThickness - 2, maximum, max(24, (metrics.lineThickness * 0.78).rounded()))
        let radius = min(along, across) * (miniature ? 0.28 : 0.5)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return HStack(spacing: 5) {
            if miniature {
                DesktopDiagram(screen: item.screen, frames: item.frames, small: true)
                    .frame(width: min(46, width - 8), height: min(32, height - 6))
            } else {
                Text("\(item.number)").font(.system(size: min(16, max(12, across * 0.52)), weight: .semibold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.85)
                if item.current && metrics.showsName, let name = item.name {
                    Text(name).font(SettingsFont.control.weight(.medium)).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .padding(.horizontal, miniature || metrics.wraps ? 2 : horizontal ? 5 : 1)
        .frame(width: horizontal ? along : across, height: horizontal ? across : along)
        .background {
            if item.current {
                shape.fill(Color.accentColor)
            } else if selected {
                shape.fill(.primary.opacity(0.12))
            }
        }
        .foregroundStyle(item.current ? Color.white : .primary)
        .scaleEffect(selected && !reduceMotion ? 1.08 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selected)
    }
}

struct DesktopDiagram: View {
    let screen: BTRect
    let frames: [BTRect]
    var small = false
    var icons: [NSImage?] = []
    var labels: [String] = []
    var vacancies: [BTRect] = []
    var windowIDs: [WindowID] = []
    var thumbnails: WindowThumbnails?

    var body: some View {
        GeometryReader { proxy in
            if let map = DesktopPreviewGeometry(display: screen, canvas: .init(width: proxy.size.width, height: proxy.size.height)) {
                let background = map.displayFrame
                RoundedRectangle(cornerRadius: small ? 4 : 10)
                    .fill(.primary.opacity(0.09))
                    .overlay(RoundedRectangle(cornerRadius: small ? 4 : 10).strokeBorder(.primary.opacity(0.26)))
                    .frame(width: background.size.width, height: background.size.height)
                    .position(x: background.midX, y: background.midY)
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
            shape.fill(.primary.opacity(small ? 0.60 : 0.16))
            if !small, side >= 12 {
                if let thumbnails, windowIDs.indices.contains(index), let image = thumbnails.images[windowIDs[index]] {
                    Image(nsImage: image).resizable().scaledToFill()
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
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.28), lineWidth: small ? 0.5 : 1))
        .position(x: frame.midX, y: frame.midY)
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
                HStack {
                    Text(ids.count == 1 ? "1 window" : "\(ids.count) windows")
                    Spacer()
                    Text(item.current ? "Current desktop" : "Click to switch")
                        .fontWeight(.medium)
                }.font(.callout)
            }
            .padding(14)
            .frame(height: Self.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.label + (item.current ? ", current desktop" : ", switch to desktop"))
        .onAppear { for id in ids { thumbnails?.show(id, visible: true) } }
        .onDisappear { for id in ids { thumbnails?.show(id, visible: false) } }
    }
}

/// Scope metadata and image requests to verified members of this one desktop.
struct DesktopPreviewContent {
    let item: DesktopBarItem
    let members: [WindowInventory.Row]

    init?(_ target: NativeSpaceID, bar: DesktopBarSnapshot, source: WorkspaceObservation) {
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
        self.item = item
        self.members = members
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
