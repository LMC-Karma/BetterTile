// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// Read-only geometry shares the editor's calculation and ordered preference labels.
struct SavedLayoutPagePreview: View {
    let document: SavedLayoutDocument
    var applications: [String: ApplicationChoice]
    var workArea: BTRect? = nil
    var states: [String: SavedLayoutSlotStatus] = [:]
    var choice: (String, @escaping () -> Void) -> AnyView? = { _, _ in nil }
    var appGroups: AppGroupsDocument = .init()
    @State private var choosingSlot: String?

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                SettingsStageBackdrop()
                    .clipShape(.settings(SavedLayoutStage.radius))
                    .overlay(RoundedRectangle.settings(SavedLayoutStage.radius).strokeBorder(Color.black.opacity(0.08)))
                ForEach(document.layout.map { SavedLayoutCanvas.leaves($0, paneGap: document.paneGap) } ?? []) { leaf in
                    tile(SavedLayoutCanvas.slotIDs(in: leaf.node, document: document), rect: leaf.rect, size: proxy.size)
                }
                ForEach(Array((document.windows + document.floats).enumerated()), id: \.element.slot) { index, rectangle in
                    tile([rectangle.slot], rect: rectangle.rect, size: proxy.size, label: "Rectangle \(index + 1)")
                }
            }
        }
        .aspectRatio(workArea.map { $0.size.width / max(1, $0.size.height) } ?? 1.6, contentMode: .fit)
    }

    private func tile(_ slots: [String], rect: NormalizedRect, size: CGSize, label: String? = nil) -> some View {
        let width = max(1, size.width * rect.width - 12)
        let height = max(1, size.height * rect.height - 12)
        return ScrollView {
            SavedLayoutPreviewTileContent(document: document, slots: slots, height: height, label: label,
                applications: applications, appGroups: appGroups, choice: choice, choosingSlot: $choosingSlot)
        }
        .scrollIndicators(.hidden)
        .frame(width: width, height: height)
        // A frosted window on the stage, with the stage ink for its text.
        .background(SavedLayoutStage.window, in: RoundedRectangle.settings(SettingsRadius.pane))
        .overlay(RoundedRectangle.settings(SettingsRadius.pane).strokeBorder(SavedLayoutStage.windowRim, lineWidth: 1))
        .foregroundStyle(SavedLayoutStage.ink)
        .position(x: size.width * (rect.x + rect.width / 2), y: size.height * (rect.y + rect.height / 2))
    }

    static func needsRecovery(_ state: SavedLayoutSlotStatus?) -> Bool {
        switch state { case .failed, .needsChoice: true; default: false }
    }
}


/// A small screen: a desktop picture with a frosted window for every pane, and its app icon. Workspaces and
/// the Saved Layouts gallery both use it, so a saved arrangement looks the same on both pages.
struct LayoutPicture: View {
    private struct Window {
        var rect: NormalizedRect
        var preference: AppPreference?
    }

    private let windows: [Window]
    @Environment(\.colorScheme) private var colorScheme

    /// Nil draws an empty desktop.
    init(document: SavedLayoutDocument?) {
        let slots = Dictionary(document?.slots.map { ($0.id, $0.prefer.first) } ?? [], uniquingKeysWith: { first, _ in first })
        windows = document.map(SavedLayoutMenuThumbnailMetrics.frames)?.map { rect, slot in
            Window(rect: rect, preference: slot.flatMap { slots[$0] ?? nil })
        } ?? []
    }

    /// The windows of a desktop that is not saved.
    init(desktop: DesktopBarItem, apps: [WindowID: String]) {
        let screen = desktop.screen, size = screen.size
        windows = size.width < 1 || size.height < 1 ? [] : zip(desktop.frames, desktop.windows).map { frame, id in
            Window(rect: .init(x: (frame.minX - screen.minX) / size.width, y: (frame.minY - screen.minY) / size.height,
                               width: frame.size.width / size.width, height: frame.size.height / size.height), preference: apps[id].map(AppPreference.app))
        }
    }

    static let margin: CGFloat = 4
    static let gap: CGFloat = 1.5
    static let largestIcon: CGFloat = 32

    /// The icon in the middle of its window, about half as high as the window. Nil when 10 pt do not fit.
    static func iconRect(in window: CGRect) -> CGRect? {
        let edge = min(largestIcon, min(window.width, window.height) * 0.56).rounded()
        guard edge >= 10 else { return nil }
        return CGRect(x: window.midX - edge / 2, y: window.midY - edge / 2, width: edge, height: edge)
    }

    var body: some View {
        let dark = colorScheme == .dark
        var icons: [String: NSImage] = [:]
        for case let .app(id)? in windows.map(\.preference) where icons[id] == nil {
            icons[id] = SavedLayoutMenuIconCache.pictures.icon(for: id, dark: dark)
        }
        return Canvas { [icons] context, size in
            let area = CGRect(origin: .zero, size: size).insetBy(dx: Self.margin, dy: Self.margin)
            for window in windows {
                let frame = CGRect(x: area.minX + window.rect.x * area.width, y: area.minY + window.rect.y * area.height,
                                   width: window.rect.width * area.width, height: window.rect.height * area.height)
                    .insetBy(dx: Self.gap, dy: Self.gap)
                guard frame.width > 1, frame.height > 1 else { continue }
                let shape = Path(roundedRect: frame, cornerRadius: SettingsRadius.pane, style: .continuous)
                context.fill(shape, with: .color(SavedLayoutStage.window))
                context.stroke(shape, with: .color(SavedLayoutStage.windowRim), lineWidth: 0.75)
                guard let rect = Self.iconRect(in: frame) else { continue }
                switch window.preference {
                case let .app(id):
                    if let icon = icons[id] { context.draw(Image(nsImage: icon).interpolation(.high), in: rect) }
                case .group:
                    var symbol = context.resolve(Image(systemName: "square.stack.3d.up"))
                    symbol.shading = .color(SavedLayoutStage.ink)
                    context.draw(symbol, in: rect.insetBy(dx: rect.width * 0.12, dy: rect.height * 0.12))
                case nil: break
                }
            }
        }
        .background(SettingsStageBackdrop())
        .accessibilityHidden(true)
    }
}

/// Pane content has an intrinsic height so compact layouts can choose a native action that fits.
struct SavedLayoutPreviewTileContent: View {
    let document: SavedLayoutDocument
    let slots: [String]
    let height: CGFloat
    var label: String? = nil
    var applications: [String: ApplicationChoice]
    var appGroups: AppGroupsDocument = .init()
    var choice: (String, @escaping () -> Void) -> AnyView?
    @Binding var choosingSlot: String?

    var body: some View {
        Group {
            if height < 120 { compactContent }
            else { expandedContent }
        }
        .frame(maxWidth: .infinity, minHeight: max(1, height - 16)).padding(8)
    }

    private var availableChoices: [String] { slots.filter { choice($0, { choosingSlot = nil }) != nil } }

    var compactChoicePresentation: Binding<Bool> {
        let choices = availableChoices
        return Binding(get: { choosingSlot.map { choices.contains($0) } == true },
            set: { if !$0, let id = choosingSlot, slots.contains(id) { choosingSlot = nil } })
    }

    /// A two-column picture can be only 250 points wide. Keep the action
    /// readable when the full name and native button padding do not fit.
    private var choiceLabel: some View {
        ViewThatFits(in: .horizontal) {
            Text("Choose Window").fixedSize()
            Text("Choose…").fixedSize()
            Image(systemName: "macwindow.on.rectangle")
        }
    }

    private func chooseWindow(_ id: String, chooser: AnyView) -> some View {
        Button { choosingSlot = id } label: { choiceLabel }
            .font(SettingsFont.caption).controlSize(.small)
            .accessibilityLabel("Choose Window").help("Choose Window")
            .popover(isPresented: Binding(get: { choosingSlot == id }, set: { if !$0 { choosingSlot = nil } })) { chooser }
    }

    @ViewBuilder private var compactContent: some View {
        let choices = availableChoices
        if choices.count == 1, let id = choices.first, let chooser = choice(id, { choosingSlot = nil }) {
            chooseWindow(id, chooser: chooser)
        } else if !choices.isEmpty {
            Menu {
                ForEach(choices, id: \.self) { id in
                    Button(preferenceTitle(id)) { choosingSlot = id }
                }
            } label: { choiceLabel }
            .accessibilityLabel("Choose Window").help("Choose Window")
            .font(SettingsFont.caption).controlSize(.small)
            .popover(isPresented: compactChoicePresentation) {
                if let id = choosingSlot, let chooser = choice(id, { choosingSlot = nil }) { chooser }
            }
        } else {
            Text(slots.first.map(preferenceTitle) ?? label ?? "Empty pane")
                .font(SettingsFont.caption).lineLimit(1).foregroundStyle(SavedLayoutStage.secondaryInk)
        }
    }

    private func preferenceTitle(_ id: String) -> String {
        guard let slot = document.slots.first(where: { $0.id == id }), let first = slot.prefer.first else { return "Any window" }
        return SavedLayoutPreferencePresentation(first, applications: applications, groups: appGroups).title
    }

    private var expandedContent: some View {
        VStack(spacing: 8) {
            if let label { Text(label).font(SettingsFont.caption).foregroundStyle(SavedLayoutStage.secondaryInk) }
            if slots.isEmpty { Text("Empty pane").font(SettingsFont.caption).foregroundStyle(SavedLayoutStage.secondaryInk) }
            ForEach(slots, id: \.self) { id in
                if let slot = document.slots.first(where: { $0.id == id }) {
                    SavedLayoutPreferenceLabel(preferences: slot.prefer, applications: applications, groups: appGroups,
                        compact: height < 180 || slots.count > 1)
                    if let chooser = choice(id, { choosingSlot = nil }) {
                        chooseWindow(id, chooser: chooser)
                    }
                }
            }
        }
    }
}
