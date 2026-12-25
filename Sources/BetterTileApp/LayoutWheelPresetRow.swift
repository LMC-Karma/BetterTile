// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import SwiftUI

/// Chooses the preset that opens with the wheel, and manages the list. The
/// rest of the page edits the chosen preset.
struct LayoutWheelPresetRow: View {
    let model: BetterTileModel
    @State private var question = Question.add
    @State private var isAsking = false
    @State private var name = ""

    private enum Question { case add, rename, reset, delete }

    private var settings: CommandSettings { model.commandSettings.settings }
    private var active: LayoutWheelPreset { settings.active }
    private var isFull: Bool { settings.presets.count >= CommandSettings.maximumPresets }

    var body: some View {
        SettingsRow("Preset", caption: model.commandSettingsProblem
            ?? Self.hint(model.configuration.layoutWheel.triggers, presets: settings.presets.count)) {
            HStack(spacing: SettingsSpacing.s2) {
                Picker("Preset", selection: Binding(get: { settings.activePreset }, set: { model.activateWheelPreset($0) })) {
                    ForEach(settings.presets) { Text($0.name).tag($0.id) }
                }
                // A short name makes a narrow popup, which stays beside the button.
                .labelsHidden().frame(width: 200, alignment: .trailing)
                Menu {
                    Button("Add Preset…") { ask(.add, "New Preset") }.disabled(isFull)
                    Button("Duplicate") { change { $0.duplicatePreset($1) } }.disabled(isFull)
                    Button("Rename…") { ask(.rename, active.name) }
                    Divider()
                    Button("Reset Preset…") { ask(.reset) }
                    Button("Delete Preset…", role: .destructive) { ask(.delete) }.disabled(settings.presets.count < 2)
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).buttonStyle(.bordered).buttonBorderShape(.circle).menuIndicator(.hidden).fixedSize()
                    .help("Add, rename, duplicate, reset or delete a preset")
            }
        }
        .disabled(model.commandSettingsProblem != nil)
        .alert(question == .rename ? "Rename Preset" : "Add Preset", isPresented: asks(.add, .rename)) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button(question == .rename ? "Rename" : "Add", action: saveName)
                .disabled(settings.presetName(name) == nil)
        } message: {
            if question == .add { Text("The new preset starts with the standard window slots.") }
        }
        .alert("Reset “\(active.name)”?", isPresented: asks(.reset)) {
            Button("Cancel", role: .cancel) {}
            Button("Reset Preset", role: .destructive) { change { $0.resetPreset($1) } }
        } message: {
            Text(LayoutWheelPreset.builtIn(active.id) == nil
                ? "Its slots return to the standard window slots. The name stays."
                : "Its slots return to the ones that came with BetterTile. The name stays.")
        }
        .alert("Delete “\(active.name)”?", isPresented: asks(.delete)) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Preset", role: .destructive) { change { $0.deletePreset($1) } }
        } message: {
            Text(LayoutWheelPreset.builtIn(active.id) == nil
                ? "You cannot get this preset back."
                : "Reset Layout Wheel brings this preset back as it came.")
        }
    }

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

    /// An open wheel can make another preset active when it closes. The change
    /// still belongs to the preset that this row shows.
    private func change(_ change: (inout CommandSettings, UUID) -> Bool) {
        let id = settings.activePreset
        model.changeWheelPresets { change(&$0, id) }
    }

    private func ask(_ next: Question, _ name: String = "") {
        self.name = name
        question = next
        isAsking = true
    }

    private func asks(_ kinds: Question...) -> Binding<Bool> {
        Binding(get: { isAsking && kinds.contains(question) }, set: { if !$0 { isAsking = false } })
    }

    private func saveName() {
        let name = name
        if question == .rename {
            change { $0.renamePreset($1, to: name) }
        } else {
            model.changeWheelPresets { $0.addPreset(named: name) }
        }
    }
}
