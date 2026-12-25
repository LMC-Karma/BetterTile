// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

struct LayoutWheelSettings: View {
    // Enable only after the actual keyboard and Jump client preserve right-side identity.
    private static let rightControlIsValidated = false
    @Bindable var model: BetterTileModel
    @State private var editing: LayoutWheelEditorSelection = .slot(.init(ring: .inner, sector: .top))
    @State private var allFans = false
    @State private var expanded: Set<LayoutWheelSector> = [.top]
    @State private var showingPicker = false
    @State private var confirmingReset = false
    @State private var showingFineTuning = false
    /// The tab the sheet opens on. The search opens the tab of its result.
    @State private var fineTuningTab = LayoutWheelFineTuningTab.look
    @Environment(\.settingsSearch) private var search
    @State private var bodies = LayoutWheelEditorBody()
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale

    /// - Parameter bodies: The editor's wheel-body cache; tests pass one to watch it.
    init(model: BetterTileModel, initiallyShowsAllFans: Bool = false, bodies: LayoutWheelEditorBody? = nil) {
        self.model = model
        _allFans = State(initialValue: initiallyShowsAllFans)
        if let bodies { _bodies = State(initialValue: bodies) }
    }

    /// With the user's own names for what the slots hold.
    private var wheel: LayoutWheelConfiguration {
        var wheel = model.configuration.layoutWheel
        wheel.names = wheel.names(model.commands.title)
        return wheel
    }
    private var activePreset: LayoutWheelPreset { model.commandSettings.settings.active }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsSpacing.s6) {
                ForEach(activationProblems, id: \.self) { problem in
                    NoticeBanner(.problem, title: problem).settingsSearchRecedes()
                }
                if !wheel.isEnabled {
                    NoticeBanner(.info, title: "The Layout Wheel is off",
                                 message: "You can still edit it. Changes apply when you turn it on.")
                        .settingsSearchRecedes()
                }
                SettingsGroup(searchTitle: "Wheel") {
                    SettingsRow("Layout Wheel", caption: "Hold your trigger, point to an action, then release to apply. Release in the center or press Escape to cancel.") {
                        Toggle("Layout Wheel", isOn: binding(\.isEnabled)).labelsHidden().toggleStyle(.switch)
                    }
                    LayoutWheelPresetRow(model: model)
                }
                contentControls
                HStack(alignment: .top, spacing: SettingsSpacing.s4) {
                    editWheel
                    LayoutWheelSlotList(wheel: wheel, currentMode: model.activeLayoutMode,
                                        builtIn: LayoutWheelPreset.builtIn(activePreset.id),
                                        commandList: { model.wheelCommandList }, editing: $editing,
                                        showingPicker: $showingPicker, select: select, update: update,
                                        addChild: addChild, resetGroup: resetGroup)
                        .frame(width: Self.inspectorWidth)
                        .settingsSearchLoose("Edit wheel")
                }
                appearance
                triggers
                LayoutWheelSettingsPreview(configuration: wheel,
                    overlayAppearance: model.configuration.overlayAppearance, currentMode: model.activeLayoutMode)
                    .settingsSearchRecedes()
                SettingsSeparator()
                HStack {
                    Text("Edits are reflected in the preview.").font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                    Spacer()
                    Button("Reset Layout Wheel…") { confirmingReset = true }
                }
                .padding(.horizontal, SettingsMetrics.groupEdgeInset)
                .settingsSearchControl("Reset Layout Wheel")
            }
            .padding(SettingsSpacing.s6)
        }
        .font(SettingsFont.body)
        .background(LayoutWheelEditorBodyLifetime(bodies: bodies).frame(width: 0, height: 0))
        .onAppear { resetSelection() }
        .onDisappear { bodies.removeAll() }
        .onChange(of: search?.sheet, initial: true) { _, sheet in
            guard case let .fineTuning(tab) = sheet else { return }
            fineTuningTab = tab
            showingFineTuning = true
            search?.sheetOpened()
        }
        .onChange(of: activePreset.id) { resetSelection() }
        .onChange(of: wheel.style) { resetSelection() }
        .onChange(of: wheel.levelCount) { resetSelection() }
        .onChange(of: allFans) { expanded = visibleFans }
        .alert("Reset Layout Wheel?", isPresented: $confirmingReset) {
            Button("Cancel", role: .cancel) {}
            Button("Reset Layout Wheel", role: .destructive) {
                model.resetLayoutWheel()
                allFans = false
                resetSelection()
            }
        } message: {
            Text(Self.resetMessage(canSavePresets: model.commandSettings.canSave))
        }
    }

    static func resetMessage(canSavePresets: Bool) -> String {
        let shared = "The triggers, size, style and Fine Tuning return to their defaults."
        guard canSavePresets else { return shared + " The slots, levels and content return to the standard ones." }
        return shared + " Windows, Balanced and Layouts & Desktops come back with their own names, slots, levels and content, "
            + "also when you deleted them, and Windows becomes the chosen preset. Presets that you made stay."
    }

    private var contentControls: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
            HStack(spacing: SettingsSpacing.s2) {
                HStack(spacing: SettingsSpacing.s2) {
                    SettingsSearchTitle("Content").font(SettingsFont.headline).foregroundStyle(SettingsColor.text1)
                    Picker("Content", selection: binding(\.style)) {
                        Text("Custom").tag(LayoutWheelStyle.custom)
                        Text("Grouped").tag(LayoutWheelStyle.grouped)
                    }.settingsSegmented()
                }
                .settingsSearchControl("Content")
                Spacer(minLength: SettingsSpacing.s3)
                HStack(spacing: SettingsSpacing.s2) {
                    SettingsSearchTitle("Levels").font(SettingsFont.headline).foregroundStyle(SettingsColor.text1)
                    Picker("Levels", selection: binding(\.levelCount)) {
                        Text("One Level").tag(LayoutWheelLevelCount.one)
                        Text("Two Levels").tag(LayoutWheelLevelCount.two)
                    }.settingsSegmented()
                }
                .settingsSearchControl("Levels")
            }
            .padding(.horizontal, SettingsMetrics.groupEdgeInset)
            HelpText(wheel.style == .grouped
                ? (wheel.levelCount == .one ? "Eight groups in one ring. Your Custom assignments stay saved."
                   : "Eight groups and a separate inner ring. Your Custom assignments stay saved.")
                : "Assign any command to a slot. Grouped assignments stay saved.")
                .settingsSearchRecedes()
        }
    }

    static let inspectorWidth: CGFloat = 264

    /// Edit wheel: a small desk with the product wheel body on it and the editing overlays.
    private var editWheel: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
            HStack {
                SettingsSearchTitle("Edit wheel").font(SettingsFont.headline).foregroundStyle(SettingsColor.text1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if wheel.style == .grouped {
                    Picker("Visible fans", selection: $allFans) {
                        Text("All fans").tag(true)
                        Text("One fan").tag(false)
                    }
                    .settingsSegmented()
                    .settingsSearchControl("Visible fans")
                }
            }
            .frame(minHeight: 22)
            .padding(.horizontal, SettingsMetrics.groupEdgeInset)
            VStack(spacing: 0) {
                HStack {
                    Text("Click an icon to assign it").settingsStageChip()
                    Spacer(minLength: 0)
                }
                LayoutWheelEditorDiagram(wheel: wheel, currentMode: model.activeLayoutMode,
                    selection: editing, allFans: allFans, expanded: expanded,
                    picture: bodies.picture(for: bodyKey), wheelDark: wheelIsDark, opaque: wheelIsOpaque,
                    blurTranslucency: bodyKey.blurTranslucency, select: select, toggleFan: toggleFan)
                    .padding(.vertical, SettingsSpacing.s1)
                if wheel.style == .grouped {
                    HStack {
                        Text(allFans ? "Fans spread apart for editing" : "One group at a time").settingsStageChip()
                        Spacer()
                        Button { expanded = expanded.isEmpty ? visibleFans : [] } label: {
                            Text(expanded.isEmpty ? "Expand fans" : "Collapse fans").settingsStageChip()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(SettingsSpacing.s2)
            .background { LayoutWheelDesk() }
            .clipShape(.settings(SettingsRadius.group))
            .overlay(RoundedRectangle.settings(SettingsRadius.group).strokeBorder(.black.opacity(0.1), lineWidth: 1))
            .settingsSearchCard("Edit wheel", kind: .setting)
            // Reopening the window makes the cache active again, which reruns this and renders the body.
            .task(id: BodyLoad(key: bodyKey, active: bodies.isActive)) {
                let key = bodyKey
                // A tint change (the translucency slider) waits until the value settles; the next
                // change cancels the wait. The old picture stays in place meanwhile.
                if bodies.canDefer(key) {
                    do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                }
                bodies.load(key)
            }
            HStack(alignment: .top, spacing: SettingsSpacing.s3) {
                HelpText(wheel.style == .grouped
                    ? "Chevrons open each group. A dot marks a sub-menu."
                    : "Empty cancels the gesture. Hidden outer assignments stay saved.")
                if wheel.style == .custom {
                    Button("Swap Inner and Outer Rings") { update { $0.swapRings() } }
                        .controlSize(.small).buttonBorderShape(.capsule).fixedSize()
                        .settingsSearchControl("Swap Inner and Outer Rings")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .modifier(SettingsSearchAnchor(title: "Edit wheel"))
    }

    /// The wheel's own appearance, not the Settings appearance: System follows macOS.
    private var wheelIsDark: Bool {
        switch wheel.appearance.liquid.appearance {
        case .system: LayoutWheelLiquidDefaults.systemDark
        case .light: false
        case .dark: true
        }
    }

    /// The overlay's opaque fallback: Reduce Transparency, Increase Contrast, or Liquid Glass off.
    private var wheelIsOpaque: Bool {
        reduceTransparency || contrast == .increased || !model.configuration.overlayAppearance.useLiquidGlass
    }

    private var bodyKey: LayoutWheelEditorBody.Key {
        // The editor never draws the wheel larger than its 640 pt canvas, so the body needs at most
        // this many pixels for each renderer point.
        let geometry = LayoutWheelEditorBodyGeometry(style: wheel.style, levelCount: wheel.levelCount)
        let radius = LayoutWheelEditorGeometry.rimRadius(wheel.levelCount)
        return .init(configuration: wheel, dark: wheelIsDark, opaque: wheelIsOpaque,
                     appearance: model.configuration.overlayAppearance,
                     pixelsPerPoint: radius / geometry.outerRadius * displayScale,
                     dropletPixelsPerPoint: LayoutWheelEditorGeometry.childScale * displayScale)
    }

    private struct BodyLoad: Hashable {
        var key: LayoutWheelEditorBody.Key
        var active: Bool
    }

    private func addChild() {
        guard let sector = editing.group else { return }
        update { editing.addChild(in: &$0) }
        expanded.insert(sector)
        showingPicker = true
    }

    private func resetGroup(_ sector: LayoutWheelSector) {
        update { $0.groupOverrides.removeValue(forKey: sector.rawValue) }
        editing = .group(sector)
    }

    private var appearance: some View {
        LayoutWheelAppearanceControls(appearance: binding(\.appearance)) {
            fineTuningTab = .look
            showingFineTuning = true
        }
            .sheet(isPresented: $showingFineTuning) {
                LayoutWheelFineTuningSheet(appearance: binding(\.appearance), initialTab: fineTuningTab, configuration: wheel,
                    overlayAppearance: model.configuration.overlayAppearance, currentMode: model.activeLayoutMode)
            }
    }

    private var triggers: some View {
        SettingsGroup(searchTitle: "Open the wheel") {
            HStack(alignment: .firstTextBaseline) {
                SettingsSearchTitle("Open the wheel", kind: .group).font(SettingsFont.headline).foregroundStyle(SettingsColor.text1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Reset") { update { $0.triggers = .init() } }.buttonStyle(.link)
            }
        } content: {
            SettingsRow("Keyboard modifiers", caption: "Hold the keys, point, then release.") {
                Toggle("Keyboard modifiers", isOn: binding(\.triggers.keyboardEnabled)).labelsHidden().toggleStyle(.switch)
            }
            SettingsRow("Modifier keys") { modifierKeycaps }
            SettingsRow("Hold delay") { Text("220 ms · fixed").foregroundStyle(SettingsColor.text2) }
            SettingsRow("Mouse trigger", caption: "Reserves only the chosen click in every app.") {
                Picker("Mouse trigger", selection: binding(\.triggers.mouse)) {
                    Text("Off").tag(LayoutWheelTriggers.Mouse.off)
                    Text("Middle click").tag(LayoutWheelTriggers.Mouse.middleClick)
                    Text("Option + Middle click").tag(LayoutWheelTriggers.Mouse.optionMiddleClick)
                }.labelsHidden().frame(width: 210)
            }
        } footer: {
            // Without a file for the presets, the open wheel cannot swap them.
            HelpText(LayoutWheelPresetRow.triggerHelp(wheel.triggers,
                presets: model.commandSettingsProblem == nil ? model.commandSettings.settings.presets.count : 1))
            if wheel.triggers.mouse != .off {
                HelpText(wheel.triggers.mouse == .middleClick
                    ? "BetterTile reserves plain middle clicks in every app. Modified middle clicks keep their normal action."
                    : "Hold Option, press the middle button, then release the button to apply. Plain middle clicks keep their normal action. Option–middle clicks are reserved in every app.")
            }
        }
    }

    /// A row of toggle buttons, one for each modifier, as on the earlier Layout Wheel page.
    /// Right Control, once validated, is one more button of the same kind. It replaces the chord.
    private var modifierKeycaps: some View {
        HStack(spacing: SettingsSpacing.s2) {
            ForEach(LayoutWheelModifier.all, id: \.modifier) { keycap in
                Toggle(isOn: modifierBinding(keycap.modifier)) {
                    HStack(spacing: 5) {
                        Text(keycap.symbol).font(.body.monospaced())
                        Text(keycap.name)
                    }
                }
                .toggleStyle(.button)
                .disabled(isLockedModifier(keycap.modifier))
                .accessibilityLabel(keycap.name)
                .accessibilityHint(
                    isLockedModifier(keycap.modifier)
                        ? "Locked. The wheel needs at least two modifiers."
                        : "Include in the Layout Wheel trigger."
                )
            }
            if Self.rightControlIsValidated {
                Toggle(isOn: rightControlBinding) {
                    HStack(spacing: 5) {
                        Text("⌃").font(.body.monospaced())
                        Text("Right Control")
                    }
                }
                .toggleStyle(.button)
                .accessibilityLabel("Right Control")
                .accessibilityHint("Use only the right Control key as the trigger.")
            }
        }
        // Each keycap keeps its whole name, such as "Command" at the 980 pt minimum width; the row's short
        // title gives way instead.
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Trigger modifiers")
    }

    /// The wheel needs two modifiers, so the last two stay switched on rather
    /// than letting Settings write a state the configuration would reject.
    private func isLockedModifier(_ modifier: ShortcutModifiers) -> Bool {
        wheel.triggers.isLocked(modifier)
    }

    /// While Right Control is the trigger, no chord button is on. Pressing one returns to the
    /// stored chord.
    private func modifierBinding(_ modifier: ShortcutModifiers) -> Binding<Bool> {
        Binding(
            get: { wheel.triggers.isOn(modifier) },
            set: { isOn in update { $0.triggers.setModifier(modifier, enabled: isOn) } }
        )
    }

    private var rightControlBinding: Binding<Bool> {
        Binding(
            get: { wheel.triggers.keyboard == .rightControl },
            set: { isOn in update { $0.triggers.keyboard = isOn ? .rightControl : .modifiers } }
        )
    }

    private var visibleFans: Set<LayoutWheelSector> {
        allFans ? Set(LayoutWheelSector.allCases.filter { !wheel.group(at: $0).options.isEmpty }) : [editing.group ?? .top]
    }
    private func resetSelection() {
        editing = wheel.style == .grouped ? .group(.top) : .slot(.init(ring: .inner, sector: .top))
        expanded = visibleFans
        showingPicker = false
    }
    private func select(_ item: LayoutWheelEditorSelection) {
        editing = item
        showingPicker = false
        if let sector = item.group {
            if !allFans { expanded = [sector] } else { expanded.insert(sector) }
        }
    }
    private func toggleFan(_ sector: LayoutWheelSector) {
        if expanded.contains(sector) { expanded.remove(sector) }
        else { if !allFans { expanded.removeAll() }; expanded.insert(sector) }
    }
    var activationProblems: [String] {
        var problems: [String] = []
        if let refusal = model.layoutWheelRefusal { problems.append(refusal) }
        if let failure = model.layoutWheelMonitoringFailure { problems.append(failure) }
        if wheel.triggers.keyboard == .rightControl, !Self.rightControlIsValidated {
            problems.append("Right Control has not been validated on this keyboard and remote connection. Choose a modifier chord until it is validated.")
        }
        if !model.hasAccessibilityPermission { problems.append("Accessibility permission is required before the Layout Wheel can move a window.") }
        if wheel.isEnabled, !wheel.triggers.keyboardEnabled, wheel.triggers.mouse == .off {
            problems.append("The Layout Wheel is on but has no trigger. Turn on keyboard modifiers or choose a mouse trigger.")
        }
        return problems
    }
    private func binding<Value>(_ keyPath: WritableKeyPath<LayoutWheelConfiguration, Value>) -> Binding<Value> {
        Binding(get: { wheel[keyPath: keyPath] }, set: { value in update { $0[keyPath: keyPath] = value } })
    }
    private func update(_ change: (inout LayoutWheelConfiguration) -> Void) {
        model.updateConfiguration { change(&$0.layoutWheel) }
    }
}

struct LayoutWheelModifier {
    let modifier: ShortcutModifiers
    let name: String
    let symbol: String

    static let all: [Self] = [
        Self(modifier: .control, name: "Control", symbol: "⌃"),
        Self(modifier: .option, name: "Option", symbol: "⌥"),
        Self(modifier: .shift, name: "Shift", symbol: "⇧"),
        Self(modifier: .command, name: "Command", symbol: "⌘"),
    ]
}

/// Ties the editor body to the Settings window: closing the window frees it.
private struct LayoutWheelEditorBodyLifetime: NSViewRepresentable {
    let bodies: LayoutWheelEditorBody
    func makeNSView(context: Context) -> Host { Host(bodies: bodies) }
    func updateNSView(_ view: Host, context: Context) {}
    final class Host: NSView {
        weak var bodies: LayoutWheelEditorBody?
        init(bodies: LayoutWheelEditorBody) { self.bodies = bodies; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); bodies?.observe(window: window) }
    }
}
