// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileMacOS
import SwiftUI

/// One wheel preset: a small picture of its wheel over its name.
struct LayoutWheelPresetCard<Actions: View>: View {
    let name: String
    let picture: LayoutWheelPicture
    let isChosen: Bool
    /// The arrow keys are on this card.
    let isMarked: Bool
    /// Shared with the line of cards, so that a move of the keys between them is one change.
    let focus: FocusState<LayoutWheelPresetFocus?>.Binding
    let nameFocus: LayoutWheelPresetFocus
    /// The name while the user types it.
    let draft: Binding<String>?
    let click: (_ onName: Bool) -> Void
    let finishRenaming: (_ saves: Bool) -> Void
    @ViewBuilder let actions: Actions
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button { click(false) } label: {
            VStack(spacing: 0) {
                LayoutWheelPictureView(picture: picture, side: LayoutWheelPresetCardMetrics.picture).equatable()
                Spacer(minLength: 0)
            }
            .padding(.top, LayoutWheelPresetCardMetrics.inset)
            .frame(width: LayoutWheelPresetCardMetrics.size.width, height: LayoutWheelPresetCardMetrics.size.height)
        }
        .buttonStyle(SettingsChoiceButtonStyle(isSelected: isChosen))
        // The line of cards is one stop for Tab, and the arrows move in it.
        .focusable(false)
        .overlay(alignment: .bottom) { label }
        .overlay(alignment: .topLeading) {
            if isChosen {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 15))
                    .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
                    .padding(SettingsSpacing.s2)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topTrailing) { more }
        .overlay { if isMarked { LayoutWheelPresetFocusRing() } }
        .opacity(isEnabled ? 1 : 0.5)
        .onHover { isHovered = $0 }
        .contextMenu { actions }
        .help(name)
    }

    private var showsMore: Bool { isEnabled && (isHovered || isChosen || isMarked) }

    private var more: some View {
        Group {
            // The next stop for Tab after the line. A hidden control must not take the keys.
            if isChosen { menu.modifier(MenuKeys(actions: actions)) } else { menu.focusable(false) }
        }
        .settingsFloatingGlass(Circle())
        .padding(6)
        .opacity(showsMore ? 1 : 0)
        .allowsHitTesting(showsMore)
        .help("Preset actions")
    }

    private var menu: some View {
        Menu { actions } label: {
            Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(SettingsColor.text1)
                .frame(width: 20, height: 20).contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    @ViewBuilder private var label: some View {
        Group {
            if let draft {
                TextField("Name", text: draft)
                    .textFieldStyle(.plain).multilineTextAlignment(.center)
                    .padding(.horizontal, SettingsSpacing.s2)
                    .frame(height: 22)
                    .background(SettingsColor.controlBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.accentColor, lineWidth: SettingsSelection.choiceRingWidth))
                    .focused(focus, equals: nameFocus)
                    // A field gets the keys only when it is in view, and a new card must scroll there first.
                    // After this update: before it, the click still moves the keys.
                    .onScrollVisibilityChange { isVisible in
                        if isVisible { Task { focus.wrappedValue = nameFocus } }
                    }
                    .onSubmit { finishRenaming(true) }
                    .onExitCommand { finishRenaming(false) }
            } else {
                Text(name).fontWeight(isChosen ? .semibold : .medium)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity).frame(height: 22)
                    .contentShape(Rectangle())
                    // The first click acts at once; it does not wait for a second one.
                    .onTapGesture { click(true) }
            }
        }
        .font(SettingsFont.control)
        .foregroundStyle(SettingsColor.text1)
        .padding(.horizontal, LayoutWheelPresetCardMetrics.nameInset)
        .padding(.bottom, 5)
    }
}

/// SwiftUI's menu takes no keys here, so they open the same menu below the control.
private struct MenuKeys<Actions: View>: ViewModifier {
    let actions: Actions
    @State private var anchor = NSView()

    func body(content: Content) -> some View {
        content
            .background(MenuPanelMenuButton.MenuAnchor(view: anchor))
            .contentShape(.focusEffect, Circle())
            .focusable()
            .onKeyPress(keys: [.space, .return, .downArrow]) { _ in
                let menu = NSHostingMenu(rootView: actions)
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.isFlipped ? anchor.bounds.maxY + 5 : -5), in: anchor)
                return .handled
            }
    }
}

/// Where the keys go in the presets block.
enum LayoutWheelPresetFocus: Hashable { case cards, name(_ edit: Int) }

enum LayoutWheelPresetCardMetrics {
    static let size = CGSize(width: 128, height: 136)
    /// Narrower than a preset: it is an action, and a line that is too long then shows a part of its next card.
    /// Five presets and this card fit the Settings window at its first size.
    static let addWidth: CGFloat = 88
    static let gap = SettingsSpacing.s2
    /// From one card to the next.
    static let step = size.width + gap
    /// The soft edge of a line that continues.
    static let fade: CGFloat = 16
    /// A scroll bar that always shows, with a small space above it.
    @MainActor static let scrollBar = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) + SettingsSpacing.s1
    static let picture: CGFloat = 96
    static let inset: CGFloat = 10
    /// The longest name that comes with BetterTile fits, also in the heavier weight of the chosen card.
    static let nameInset: CGFloat = 4
}

/// The last card. It adds a preset.
struct LayoutWheelAddPresetCard: View {
    let isMarked: Bool
    let add: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: add) {
            VStack(spacing: 0) {
                Image(systemName: "plus").font(.system(size: 17, weight: .medium)).foregroundStyle(SettingsColor.text2)
                    .frame(width: 44, height: 44)
                    .overlay { Circle().strokeBorder(SettingsColor.text3, style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
                    .frame(height: LayoutWheelPresetCardMetrics.picture)
                Spacer(minLength: 0)
                Text("Add Preset").font(SettingsFont.control.weight(.medium)).foregroundStyle(SettingsColor.text1).frame(height: 22)
            }
            .padding(.top, LayoutWheelPresetCardMetrics.inset).padding(.bottom, 5)
            .frame(width: LayoutWheelPresetCardMetrics.addWidth, height: LayoutWheelPresetCardMetrics.size.height)
        }
        .buttonStyle(SettingsChoiceButtonStyle(isSelected: false))
        .focusable(false)
        .overlay { if isMarked { LayoutWheelPresetFocusRing() } }
        .opacity(isEnabled ? 1 : 0.5)
    }
}

/// The system's focus color around the card that the arrow keys are on.
private struct LayoutWheelPresetFocusRing: View {
    var body: some View {
        RoundedRectangle.settings(SettingsRadius.tile)
            .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
            .allowsHitTesting(false)
    }
}

/// The icons of a wheel on a small glass disc. It draws again only for another picture.
struct LayoutWheelPictureView: View, Equatable {
    let picture: LayoutWheelPicture
    let side: CGFloat

    var body: some View {
        // A mask keeps the ink's own color. Tinting a template mixes translucent ink differently in Dark.
        Rectangle().fill(SettingsColor.text1)
            .mask { Image(nsImage: picture.cardImage(side: side)) }
            .frame(width: side, height: side)
            .background { Color.clear.settingsFloatingGlass(Circle()).padding(side / 2 * (1 - picture.rim)) }
    }
}
