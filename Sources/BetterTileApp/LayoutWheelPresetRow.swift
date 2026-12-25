// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import SwiftUI

/// The presets as cards. A click chooses the wheel that opens, and the rest of
/// the page edits it. Each card has its own actions.
struct LayoutWheelPresetRow: View {
    let model: BetterTileModel
    /// The card that the arrow keys marked.
    @State private var cursor: Place?
    /// The mark shows only while the keys are in use.
    @State private var showsCursor = false
    @FocusState private var focus: LayoutWheelPresetFocus?
    @State private var renaming: UUID?
    @State private var name = ""
    /// Counts the edits. SwiftUI can report the end of one after the next one has started.
    @State private var edit = 0
    /// The card that took the last first click, and when.
    @State private var clicked: (id: UUID, onName: Bool, time: TimeInterval)?
    @State private var asked: LayoutWheelPreset?
    @State private var question = Question.delete
    @State private var isAsking = false

    /// The part of the line that is in view, and whether cards continue past its edges.
    @State private var line = Line()
    @State private var hidden = HiddenCards()
    /// Scroll bars that always show take their place from the cards.
    @State private var hasFixedScrollBars = NSScroller.preferredScrollerStyle == .legacy

    private typealias Metrics = LayoutWheelPresetCardMetrics
    enum Place: Hashable { case preset(UUID), add }
    private final class Line { var view = CGRect.zero }
    private struct HiddenCards: Equatable { var before = false, after = false }
    private enum Question { case reset, delete }

    private var settings: CommandSettings { model.commandSettings.settings }
    private var isFull: Bool { settings.presets.count >= CommandSettings.maximumPresets }
    private var isLocked: Bool { model.commandSettingsProblem != nil }
    private var places: [Place] { settings.presets.map { .preset($0.id) } + (isFull ? [] : [.add]) }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s3) {
            VStack(alignment: .leading, spacing: 1) {
                SettingsSearchTitle("Presets").font(SettingsFont.body).foregroundStyle(SettingsColor.text1)
                // A key's symbol stays with its name when the text wraps.
                let hint = model.commandSettingsProblem ?? Self.hint(model.configuration.layoutWheel.triggers, presets: settings.presets.count)
                Text(LayoutWheelModifier.all.reduce(hint) {
                    $0.replacingOccurrences(of: "\($1.symbol) ", with: "\($1.symbol)\u{A0}")
                })
                    .font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            cards.disabled(isLocked)
        }
        .padding(.horizontal, SettingsMetrics.rowInset)
        .padding(.top, SettingsMetrics.blockTopPadding)
        .padding(.bottom, SettingsMetrics.blockBottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsSearchRow("Presets")
        .settingsRowTestHook("Presets")
        .alert(question == .reset ? "Reset “\(asked?.name ?? "")”?" : "Delete “\(asked?.name ?? "")”?",
               isPresented: $isAsking, presenting: asked) { preset in
            Button("Cancel", role: .cancel) {}
            if question == .reset {
                Button("Reset Preset", role: .destructive) { change { $0.resetPreset(preset.id) } }
            } else {
                Button("Delete Preset", role: .destructive) { change { $0.deletePreset(preset.id) } }
            }
        } message: { preset in
            let isBuiltIn = LayoutWheelPreset.builtIn(preset.id) != nil
            Text(question == .reset
                ? (isBuiltIn ? "Its slots return to the ones that came with BetterTile. The name stays."
                             : "Its slots return to the standard window slots. The name stays.")
                : (isBuiltIn ? "Reset Layout Wheel brings this preset back as it came." : "You cannot get this preset back."))
        }
    }

    // MARK: Cards

    /// One line. More cards than fit scroll sideways, and Add Preset stays in view.
    private var cards: some View {
        let presets = settings.presets, count = CGFloat(presets.count)
        let scrollBar = hasFixedScrollBars && (hidden.before || hidden.after) ? Metrics.scrollBar : 0
        return HStack(alignment: .top, spacing: Metrics.gap) {
            ScrollViewReader { scroller in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: Metrics.gap) {
                        ForEach(presets) { card($0, scroller) }
                    }
                    .frame(height: Metrics.size.height)
                    .padding(.bottom, scrollBar > 0 ? SettingsSpacing.s1 : 0)
                }
                .frame(maxWidth: count * Metrics.step - Metrics.gap)
                .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, scroll in
                    line.view = CGRect(origin: scroll.contentOffset, size: scroll.containerSize)
                    let next = HiddenCards(before: line.view.minX > 1, after: line.view.maxX < scroll.contentSize.width - 1)
                    if next != hidden { hidden = next }
                    // The page's first layout is narrower. A line that fits later would keep that layout's
                    // offset, and its first cards would be missing.
                    if line.view.minX > 1, scroll.contentSize.width <= line.view.width + 1, let first = settings.presets.first {
                        scroller.scrollTo(first.id, anchor: .leading)
                    }
                }
                // A line that fits does not move, so the correction above never works against the user.
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .mask { fade }
                // The line opens at the chosen card. A scroll from `onAppear` is undone by the page's first layout.
                .defaultScrollAnchor(openingAnchor, for: .initialOffset)
                // The keys go with the chosen card, also after Duplicate, Delete or a swap in the open wheel.
                .onChange(of: settings.activePreset) { _, id in
                    cursor = .preset(id)
                    withAnimation { reveal(id, scroller) }
                }
                .onChange(of: cursor) { _, place in
                    if case let .preset(id) = place { withAnimation { reveal(id, scroller) } }
                }
                // A name field takes the keys only in view, and the user can have scrolled its card away.
                .onChange(of: edit) { if let renaming { withAnimation { reveal(renaming, scroller) } } }
            }
            LayoutWheelAddPresetCard(isMarked: marks(.add), add: add)
                .disabled(isFull)
                .settingsFrameProbe("preset-add")
                .help(isFull ? "BetterTile keeps up to \(CommandSettings.maximumPresets) presets."
                             : "Add a wheel that starts with the standard window slots.")
        }
        .frame(height: Metrics.size.height + scrollBar)
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
            hasFixedScrollBars = NSScroller.preferredScrollerStyle == .legacy
        }
        // Behind the cards, not around them: the controls on a card keep their own keys and focus ring.
        .background {
            Color.clear
                .focusable()
                .focused($focus, equals: .cards)
                .focusEffectDisabled()
                .onKeyPress(keys: Self.keys, phases: [.down, .repeat], action: press)
        }
        .onChange(of: focus) { old, focus in
            // The mark is for the keys. A window that opens shows none, but Tab does. A quick Tab is up again before this.
            let isKey = NSApp.currentEvent.map { [.keyDown, .keyUp].contains($0.type) } ?? false
            if focus != .cards { showsCursor = false } else if isKey { showsCursor = true }
            if focus == .cards, cursor == nil { cursor = .preset(settings.activePreset) }
            if old == .name(edit) { finishRenaming(saves: true) }
        }
        .onDisappear { finishRenaming(saves: true) }
    }

    /// A card that continues past an edge fades there.
    private var fade: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(hidden.before ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: Metrics.fade)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(hidden.after ? 0 : 1)], startPoint: .leading, endPoint: .trailing)
                .frame(width: Metrics.fade)
        }
    }

    /// Moves the line only for a card that is not fully in view, so that a second click finds the card where it was.
    private func reveal(_ id: UUID, _ scroller: ScrollViewProxy) {
        guard let index = settings.presets.firstIndex(where: { $0.id == id }) else { return }
        let start = CGFloat(index) * Metrics.step, end = start + Metrics.size.width
        let isFirst = index == 0, isLast = index == settings.presets.count - 1
        if start >= line.view.minX + (isFirst ? 0 : Metrics.fade), end <= line.view.maxX - (isLast ? 0 : Metrics.fade) { return }
        scroller.scrollTo(id, anchor: .center)
    }

    /// The first card is at the start of the line and the last one at its end; each other card is in full view between them.
    private var openingAnchor: UnitPoint {
        let index = settings.presets.firstIndex { $0.id == settings.activePreset } ?? 0
        return UnitPoint(x: CGFloat(index) / CGFloat(max(settings.presets.count - 1, 1)), y: 0)
    }

    private func card(_ preset: LayoutWheelPreset, _ scroller: ScrollViewProxy) -> some View {
        let isActive = preset.id == settings.activePreset
        return LayoutWheelPresetCard(
            name: preset.name, picture: .init(model.wheelContents(preset)),
            isChosen: isActive, isMarked: marks(.preset(preset.id)), focus: $focus, nameFocus: .name(edit),
            draft: renaming == preset.id ? $name : nil,
            click: { click(preset.id, onName: $0) },
            finishRenaming: { finishRenaming(saves: $0); takeKeys() }
        ) { actions(preset, scroller) }
            .id(preset.id)
            .settingsFrameProbe("preset-\(preset.name)")
            .settingsFrameProbe((marks(.preset(preset.id)) ? "marked-" : "unmarked-") + preset.name)
    }

    @ViewBuilder private func actions(_ preset: LayoutWheelPreset, _ scroller: ScrollViewProxy) -> some View {
        let id = preset.id
        Button("Rename…") { rename(preset) }
        Button("Duplicate") {
            guard change({ $0.duplicatePreset(id) }), let index = settings.presets.firstIndex(where: { $0.id == id }) else { return }
            let copy = settings.presets[index + 1].id
            // After this update: before it, the line does not have the copy yet.
            Task { withAnimation { reveal(copy, scroller) } }
        }.disabled(isFull)
        Divider()
        Button("Move Left") { move(id, by: -1, scroller) }.disabled(settings.presets.first?.id == id)
        Button("Move Right") { move(id, by: 1, scroller) }.disabled(settings.presets.last?.id == id)
        Divider()
        Button("Reset Preset…") { ask(.reset, preset) }
        Button("Delete Preset…", role: .destructive) { ask(.delete, preset) }.disabled(settings.presets.count < 2)
    }

    // MARK: Keys

    private func marks(_ place: Place) -> Bool { focus == .cards && showsCursor && cursor == place }

    /// The Delete key of a Mac sends this character, not the one of `KeyEquivalent.delete`.
    static let deleteKey = KeyEquivalent("\u{7F}")
    static let keys: Set<KeyEquivalent> = [.leftArrow, .rightArrow, .home, .end, .space, .return, deleteKey, .deleteForward]

    enum KeyStep: Equatable { case mark(Int), choose, delete }

    /// What a key does while the mark is on one of `count` places.
    static func step(_ key: KeyEquivalent, marked: Int, count: Int) -> KeyStep {
        switch key {
        case .leftArrow: .mark(max(marked - 1, 0))
        case .rightArrow: .mark(min(marked + 1, count - 1))
        case .home: .mark(0)
        case .end: .mark(count - 1)
        case .space, .return: .choose
        default: .delete
        }
    }

    private func press(_ press: KeyPress) -> KeyPress.Result {
        guard renaming == nil else { return .ignored }
        let places = places
        let marked = cursor.flatMap(places.firstIndex) ?? places.firstIndex(of: .preset(settings.activePreset)) ?? 0
        showsCursor = true
        switch (Self.step(press.key, marked: marked, count: places.count), places[marked]) {
        case let (.mark(next), _): cursor = places[next]
        case let (.choose, .preset(id)): choose(id)
        case (.choose, .add): add()
        case let (.delete, .preset(id)):
            guard settings.presets.count > 1, let preset = settings.presets.first(where: { $0.id == id }) else { return .ignored }
            ask(.delete, preset)
        case (.delete, .add): return .ignored
        }
        return .handled
    }

    // MARK: Actions

    @discardableResult private func change(_ change: (inout CommandSettings) -> Bool) -> Bool {
        finishRenaming(saves: true)
        return model.changeWheelPresets(change)
    }

    /// The first click on a cut card also scrolls the line, so the second click of a double click
    /// can land on another card. It still belongs to the card that took the first one. A repeat whose
    /// first click went elsewhere, such as to close a menu, is a first click here.
    private func click(_ id: UUID, onName: Bool) {
        let event = NSApp.currentEvent
        let time = event?.timestamp ?? 0
        let repeats = event.map { [.leftMouseDown, .leftMouseUp].contains($0.type) ? $0.clickCount - 1 : 0 } ?? 0
        // One interval more: macOS counts from press to press, and these times are releases.
        guard repeats > 0, let clicked, time - clicked.time <= Double(repeats + 1) * NSEvent.doubleClickInterval else {
            clicked = (id, onName, time)
            showsCursor = false
            choose(id)
            return
        }
        if clicked.onName, let preset = settings.presets.first(where: { $0.id == clicked.id }) { rename(preset) }
    }

    private func move(_ id: UUID, by offset: Int, _ scroller: ScrollViewProxy) {
        if change({ $0.movePreset(id, by: offset) }) { withAnimation { reveal(id, scroller) } }
    }

    private func choose(_ id: UUID) {
        finishRenaming(saves: true)
        cursor = .preset(id)
        focus = .cards
        if id != settings.activePreset { model.activateWheelPreset(id) }
    }

    /// The new preset is the chosen one, and its name can be typed at once.
    private func add() {
        // On a full line this card stays under the pointer. A double click still adds one preset.
        if let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp].contains(event.type), event.clickCount > 1 { return }
        // The page shows why it was refused.
        guard change({ $0.addPreset(named: "New Preset") }) else { return }
        guard let preset = settings.presets.last, preset.id == settings.activePreset else { return }
        // The new card can take the place of Add Preset. The second click of a double click is then not for its picture.
        clicked = (preset.id, false, NSApp.currentEvent?.timestamp ?? 0)
        rename(preset)
    }

    private func ask(_ next: Question, _ preset: LayoutWheelPreset) {
        finishRenaming(saves: true)
        (question, asked, isAsking) = (next, preset, true)
    }

    private func rename(_ preset: LayoutWheelPreset) {
        guard renaming != preset.id else { return }
        finishRenaming(saves: true)
        cursor = .preset(preset.id)
        (name, renaming, edit) = (preset.name, preset.id, edit + 1)
    }

    /// After Return or Escape the arrows move between the cards again. The field
    /// must be gone first: SwiftUI clears the focus together with it.
    private func takeKeys() {
        Task { if renaming == nil { focus = .cards } }
    }

    /// An empty name keeps the old one.
    private func finishRenaming(saves: Bool) {
        guard let id = renaming else { return }
        renaming = nil
        let name = name
        guard saves, settings.presets.first(where: { $0.id == id })?.name != name else { return }
        model.changeWheelPresets { $0.renamePreset(id, to: name) }
    }

    // MARK: Help

    /// What a preset is, and how to swap with the user's own trigger.
    static func hint(_ triggers: LayoutWheelTriggers, presets: Int) -> String {
        "Each preset is its own wheel with its own commands. Triggers and appearance are shared. " + swapHint(triggers, presets: presets)
    }

    private static func key(_ modifier: ShortcutModifiers) -> String {
        LayoutWheelModifier.all.first { $0.modifier == modifier }.map { "\($0.symbol) \($0.name)" } ?? ""
    }

    /// The help below the triggers. It names the one key that does not cancel.
    static func triggerHelp(_ triggers: LayoutWheelTriggers, presets: Int) -> String {
        let keyboard = presets > 1 && triggers.keyboardEnabled ? triggers.keyboardSwapModifier.map(key) : nil
        let mouse = presets > 1 && triggers.mouse != .off ? key(triggers.mouseSwapModifier) : nil
        func cancels(_ key: String?) -> String {
            key.map { "\($0) shows the next preset. Any other key or modifier cancels." } ?? "Any other key or modifier cancels."
        }
        return "Keyboard: arrows and Tab select; Return applies. " + cancels(keyboard)
            + " Pressing another key before the wheel opens cancels the hold. Mouse: release the middle button to apply."
            + (mouse == nil ? "" : " " + cancels(mouse))
    }

    private static func swapHint(_ triggers: LayoutWheelTriggers, presets: Int) -> String {
        guard presets > 1 else { return "Add a preset to keep another set of slots." }
        let mouse = triggers.mouse == .off ? nil : key(triggers.mouseSwapModifier)
        guard triggers.keyboardEnabled else {
            return mouse.map { "While the wheel is open, press \($0) to show the next preset." }
                ?? "Turn on a trigger to swap presets in the open wheel."
        }
        guard let keyboard = triggers.keyboardSwapModifier.map(key) else {
            return "Your trigger uses every modifier key. Put Next Preset in a slot to swap from the wheel."
        }
        return "While the wheel is open, press \(keyboard) to show the next preset."
            + (mouse.map { $0 == keyboard ? "" : " With the mouse, press \($0)." } ?? "")
    }
}
