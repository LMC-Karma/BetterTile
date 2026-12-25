// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

// These choices describe legacy values without changing the stored configuration.
enum DividerWidthChoice: Double, CaseIterable {
    case thin = 4, standard = 8, wide = 12

    static func nearest(to value: Double) -> Self {
        guard !value.isNaN else { return .standard }
        if value < 6 { return .thin }
        return value < 10 ? .standard : .wide
    }

    var title: String {
        switch self {
        case .thin: "Thin"
        case .standard: "Standard"
        case .wide: "Wide"
        }
    }
}

enum SwapDelayChoice: Double, CaseIterable {
    case instant = 0, short = 0.12, long = 0.3

    static func nearest(to value: Double) -> Self {
        guard !value.isNaN else { return .short }
        if value < 0.06 { return .instant }
        return value < 0.21 ? .short : .long
    }

    var title: String {
        switch self {
        case .instant: "Instant"
        case .short: "Short"
        case .long: "Long"
        }
    }
}

struct WindowLayoutSettings: View {
    /// The Window mode picture is 88 pt tall, with the badges on the title line.
    static let modePictureHeight: CGFloat = 88

    @Bindable var model: BetterTileModel
    @State private var settingsMode: LayoutMode
    private let defaults = BetterTileConfiguration()

    init(
        model: BetterTileModel,
        settingsMode: LayoutMode? = nil
    ) {
        self.model = model
        _settingsMode = State(initialValue: settingsMode ?? model.activeLayoutMode)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsSpacing.s5) {
                windowModeGroup
                modeSettingsGroup
                FocusEffectsGroup(halo: configurationBinding(\.focusHalo), effects: configurationBinding(\.focusEffects))
                resizeGroup
                appearanceGroup
                StatusMessage(model: model)
            }
            .padding(SettingsSpacing.s6)
        }
        .font(SettingsFont.body)
        .settingsSearchOpens($settingsMode) { reveals, _ in
            reveals.lazy.compactMap { if case let .mode(mode) = $0 { mode } else { nil } }.first
        }
    }

    // MARK: - Window mode

    private var windowModeGroup: some View {
        SettingsGroup("Window mode", aside: model.activeContextDescription) {
            // The cards sit 6 pt inside the group, so their 12 pt corners stay concentric with its 18 pt corners.
            HStack(alignment: .top, spacing: SettingsSpacing.s2) {
                ForEach(LayoutMode.availableModes, id: \.self) { mode in
                    PictureChoice(mode.title, detail: mode.explanation,
                                  isSelected: model.activeLayoutMode == mode,
                                  thumbnailHeight: Self.modePictureHeight,
                                  accessory: AnyView(ModeBadges(
                                      isThisDesktop: model.activeLayoutMode == mode,
                                      isDefault: model.configuration.defaultLayoutMode == mode)),
                                  action: { chooseMode(mode) }) {
                        ModeThumbnail(mode: mode, isSelected: model.activeLayoutMode == mode)
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .help(mode.explanation)
                    .settingsFrameProbe("mode card \(mode.title)")
                }
            }
            .padding(SettingsRadius.group - SettingsRadius.tile)
            SettingsRow("Default mode", caption: "Used for desktops you have not set.") {
                Picker("Default mode", selection: configurationBinding(\.defaultLayoutMode)) {
                    ForEach(LayoutMode.availableModes, id: \.self) { mode in
                        Label {
                            Text(mode.title)
                        } icon: {
                            Image(nsImage: LayoutGlyph.mode(mode).templateImage(canvasSize: LayoutModePicker.glyphSize))
                        }
                        .tag(mode)
                    }
                }
                .labelsHidden().fixedSize()
            }
            SettingsRow("Keep desktop modes when displays change", caption: "A desktop keeps its mode and layout when it moves to another screen, for example when you dock or undock. Off: from the next screen change, each screen remembers its own modes.") {
                Toggle("Keep desktop modes when displays change", isOn: configurationBinding(\.keepsDesktopLayoutsAcrossDisplays))
                    .labelsHidden().toggleStyle(.switch)
            }
            SettingsRow("When a desktop has one window", caption: "Applies in Adaptive. Keeps later size changes until another window opens or you repair the layout.") {
                Picker("When a desktop has one window", selection: configurationBinding(\.singleWindowPlacement)) {
                    Text("Leave Unchanged").tag(nil as WindowAction?)
                    ForEach(WindowAction.snapAssignableActions) { action in
                        Label { Text(action.title) } icon: { WindowActionGlyph.image(for: action) }
                            .tag(Optional(action))
                    }
                }
                .labelsHidden().fixedSize()
            }
            SettingsRow("Leave space for Dock", caption: "Keeps the Dock's area free even when the Dock hides automatically, so windows stay put when it appears.") {
                Toggle("Leave space for Dock", isOn: configurationBinding(\.leavesSpaceForDock))
                    .labelsHidden().toggleStyle(.switch)
            }
        } footer: {
            GroupFooter(
                help: "Mode cards set this desktop only. Desktops you have not set use the default mode.",
                isAtDefault: windowModeSettingsAreAtDefault,
                reset: resetWindowModeSettings
            )
        }
    }

    /// A mode card sets this desktop's mode and shows that mode's settings below. "Show settings for" can
    /// still show another mode's settings afterwards.
    private func chooseMode(_ mode: LayoutMode) {
        model.setActiveMode(mode)
        settingsMode = mode
    }

    var windowModeSettingsAreAtDefault: Bool {
        model.configuration.defaultLayoutMode == defaults.defaultLayoutMode
            && model.configuration.singleWindowPlacement == defaults.singleWindowPlacement
            && model.configuration.leavesSpaceForDock == defaults.leavesSpaceForDock
            && model.configuration.keepsDesktopLayoutsAcrossDisplays == defaults.keepsDesktopLayoutsAcrossDisplays
    }

    /// Resets the rows of the Window mode group. The mode cards set this desktop's mode, which a reset keeps.
    func resetWindowModeSettings() {
        model.updateConfiguration {
            $0.defaultLayoutMode = defaults.defaultLayoutMode
            $0.singleWindowPlacement = defaults.singleWindowPlacement
            $0.leavesSpaceForDock = defaults.leavesSpaceForDock
            $0.keepsDesktopLayoutsAcrossDisplays = defaults.keepsDesktopLayoutsAcrossDisplays
        }
    }

    // MARK: - Mode settings

    /// One group for the mode chosen in its header. "Show settings for" only chooses which mode's rows show;
    /// it changes no setting.
    private var modeSettingsGroup: some View {
        SettingsGroup(searchTitle: "Mode settings") {
            modeSettingsHeader
        } content: {
            switch settingsMode {
            case .bento: adaptiveRows
            case .tabbed: tabbedRows
            case .manual, .linked: manualRows
            }
        } footer: {
            switch settingsMode {
            case .bento: adaptiveFooter
            case .tabbed: tabbedFooter
            case .manual, .linked: manualFooter
            }
        }
    }

    private var modeSettingsHeader: some View {
        HStack(alignment: .center, spacing: SettingsSpacing.s3) {
            HStack(spacing: SettingsSpacing.s2) {
                SettingsSearchTitle("Mode settings", kind: .group)
                    .font(SettingsFont.headline)
                    .foregroundStyle(SettingsColor.text1)
                    .accessibilityAddTraits(.isHeader)
                if model.activeLayoutMode == settingsMode {
                    SettingsPill("Active on this desktop", tint: .accentColor)
                }
            }
            Spacer(minLength: SettingsSpacing.s3)
            HStack(spacing: SettingsSpacing.s2) {
                Text("Show settings for")
                    .font(SettingsFont.caption)
                    .foregroundStyle(SettingsColor.text2)
                    .accessibilityHidden(true)
                Picker("Show settings for", selection: $settingsMode) {
                    ForEach(LayoutMode.availableModes, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .settingsSegmented()
            }
        }
    }

    @ViewBuilder private var manualRows: some View {
        SettingsRow("Resize adjacent windows together", caption: "When windows share an edge, resizing one adjusts its neighbor. Available in Manual mode only.") {
            Toggle("Resize adjacent windows together", isOn: configurationBinding(\.linkedResizeEnabled))
                .labelsHidden().toggleStyle(.switch)
        }
    }

    private var manualFooter: some View {
        GroupFooter(help: "Manual keeps macOS windows with BetterTile snapping. Repair Layout switches a desktop with several windows to Adaptive.",
                    isAtDefault: model.configuration.linkedResizeEnabled == defaults.linkedResizeEnabled) {
            model.updateConfiguration { $0.linkedResizeEnabled = defaults.linkedResizeEnabled }
        }
    }

    @ViewBuilder private var adaptiveRows: some View {
        newWindowSideRow
        SettingsRow("Balance on new window", caption: "Resets pane sizes when a window joins, within its size limits. Replaces divider positions you set. Tabbed is not affected.") {
            Toggle("Balance on new window", isOn: configurationBinding(\.bentoBalancesNewWindows))
                .labelsHidden().toggleStyle(.switch)
        }
        paneGapRow
        SettingsRow("Swap delay", caption: Self.swapDelayCaption(snappingEnabled: model.configuration.snappingEnabled)) {
            Picker("Adaptive swap delay", selection: choiceBinding(\.bentoSwapHoverDelay, nearest: SwapDelayChoice.nearest)) {
                ForEach(SwapDelayChoice.allCases, id: \.self) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            .settingsSegmented()
        }
        .disabled(!model.configuration.snappingEnabled)
        .opacity(model.configuration.snappingEnabled ? 1 : MenuBarIconsGroup.disabledOpacity)
    }

    /// Drag snapping owns title-bar drags, so without it nothing swaps.
    static func swapDelayCaption(snappingEnabled: Bool) -> String {
        snappingEnabled ? "Wait before windows trade places while dragging a title bar."
            : "Turn on Drag snapping in Snap Zones to swap windows by dragging."
    }

    private var adaptiveFooter: some View {
        GroupFooter(
            help: "Instant is 0 s, Short is 0.12 s, and Long is 0.3 s. Resizing from an edge does not activate a swap target.",
            isAtDefault: adaptiveSettingsAreAtDefault,
            reset: resetAdaptiveSettings
        )
    }

    var adaptiveSettingsAreAtDefault: Bool {
        model.configuration.bentoNewWindowSide == defaults.bentoNewWindowSide
            && model.configuration.bentoBalancesNewWindows == defaults.bentoBalancesNewWindows
            && model.configuration.bentoInnerGap == defaults.bentoInnerGap
            && model.configuration.bentoSwapHoverDelay == defaults.bentoSwapHoverDelay
    }

    func resetAdaptiveSettings() {
        model.updateConfiguration {
            $0.bentoNewWindowSide = defaults.bentoNewWindowSide
            $0.bentoBalancesNewWindows = defaults.bentoBalancesNewWindows
            $0.bentoInnerGap = defaults.bentoInnerGap
            $0.bentoSwapHoverDelay = defaults.bentoSwapHoverDelay
        }
    }

    /// New window side as five icon choices. Each picture shows the pane already there and, outlined with a
    /// plus, where the new window joins.
    var newWindowSideRow: some View {
        SettingsRow("New window side", caption: "Where a new window prefers to join. Available space and window size limits may affect placement.") {
            HStack(spacing: SettingsSpacing.s2) {
                ForEach(BentoNewWindowSide.allCases, id: \.self) { side in
                    IconChoice(side.title, isSelected: model.configuration.bentoNewWindowSide == side,
                               action: { newWindowSideBinding.wrappedValue = side }) {
                        NewWindowSideGlyph(side: side)
                    }
                }
            }
            .accessibilityElement(children: .contain)
        }
    }

    var newWindowSideBinding: Binding<BentoNewWindowSide> {
        configurationBinding(\.bentoNewWindowSide)
    }

    /// Pane gap: a number field with a stepper, 0 to 12 pt, beside a sample of two windows drawn with the
    /// real gap. Each step applies at once; the model coalesces the relayout.
    var paneGapRow: some View {
        SettingsRow("Pane gap", caption: "Space between panes, 0 to 12 pt.") {
            HStack(spacing: SettingsSpacing.s3) {
                PaneGapSample(gap: model.configuration.bentoInnerGap)
                SettingsNumberField("Pane gap", value: paneGapBinding, in: 0 ... 12, step: 1, unit: "pt")
            }
        }
    }

    var paneGapBinding: Binding<Double> {
        configurationBinding(\.bentoInnerGap)
    }

    @ViewBuilder private var tabbedRows: some View {
        VStack(alignment: .leading, spacing: 1) {
            SettingsSearchTitle("Starting layout")
                .foregroundStyle(SettingsColor.text1)
            Text("Used when a desktop enters Tabbed from Manual or Adaptive.")
                .font(SettingsFont.caption)
                .foregroundStyle(SettingsColor.text2)
            LazyVGrid(columns: PictureChoice<EmptyView>.gridColumns, alignment: .leading, spacing: SettingsSpacing.s2) {
                ForEach(TabbedPreset.allCases, id: \.self) { preset in
                    PictureChoice(preset.title, isSelected: model.configuration.defaultTabbedPreset == preset,
                                  action: { model.updateConfiguration { $0.defaultTabbedPreset = preset } }) {
                        // Numbered pictures appear only here; the wheel, menus and gallery never number panes.
                        LayoutGlyphView(.layout(preset), size: 52, numbered: true)
                            .foregroundStyle(model.configuration.defaultTabbedPreset == preset ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(SettingsColor.text2))
                    }
                }
            }
            .frame(maxWidth: 600, alignment: .leading)
            .padding(.top, SettingsSpacing.s2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, SettingsMetrics.blockTopPadding)
        .padding(.bottom, SettingsMetrics.blockBottomPadding)
        .padding(.horizontal, SettingsMetrics.rowInset)
        .settingsSearchRow("Starting layout")
        SettingsRow("Place windows", caption: "Keep Adaptive panes applies only when switching from Adaptive.") {
            Picker("Place windows", selection: tabbedEntryPlacementBinding) {
                ForEach(TabbedEntryPlacement.allCases, id: \.self) { placement in
                    Text(placement.title).tag(placement)
                }
            }
            .labelsHidden().fixedSize()
        }
        if model.activeLayoutMode == .tabbed {
            SettingsRow("Apply starting layout", caption: "Uses \(model.configuration.defaultTabbedPreset.title) and keeps the current tab groups.") {
                Button("Apply to This Desktop") {
                    model.performTabbed(.preset(model.configuration.defaultTabbedPreset))
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
            }
        }
        SettingsRow("Tab bar presentation", caption: "Auto-hide reveals the bar after a short hover. Show Tab Bar gives it keyboard focus. Revealing it keeps windows in place.") {
            Picker("Tab bar presentation", selection: configurationBinding(\.tabbedStripPresentation)) {
                ForEach(TabbedStripPresentation.allCases, id: \.self) { presentation in
                    Text(presentation.title).tag(presentation)
                }
            }
            .labelsHidden().fixedSize()
        }
        SettingsRow("Restore pane size when switching tabs", caption: "A tab can grow its pane. Switching to a smaller tab restores the size you set.") {
            Toggle("Restore pane size when switching tabs", isOn: configurationBinding(\.tabbedRestoresPaneSizes))
                .labelsHidden().toggleStyle(.switch)
        }
    }

    private var tabbedFooter: some View {
        GroupFooter(
            help: "Select a tab to focus its window. Drag tabs between panes or onto an edge to split. Drag a divider to resize. Escape cancels the drag. Apply to This Desktop appears while Tabbed is active.",
            isAtDefault: tabbedSettingsAreAtDefault,
            reset: resetTabbedSettings
        )
    }

    var tabbedEntryPlacementBinding: Binding<TabbedEntryPlacement> {
        configurationBinding(\.tabbedEntryPlacement)
    }

    var tabbedSettingsAreAtDefault: Bool {
        model.configuration.defaultTabbedPreset == defaults.defaultTabbedPreset
            && model.configuration.tabbedEntryPlacement == defaults.tabbedEntryPlacement
            && model.configuration.tabbedStripPresentation == defaults.tabbedStripPresentation
            && model.configuration.tabbedRestoresPaneSizes == defaults.tabbedRestoresPaneSizes
    }

    func resetTabbedSettings() {
        model.updateConfiguration {
            $0.defaultTabbedPreset = defaults.defaultTabbedPreset
            $0.tabbedEntryPlacement = defaults.tabbedEntryPlacement
            $0.tabbedStripPresentation = defaults.tabbedStripPresentation
            $0.tabbedRestoresPaneSizes = defaults.tabbedRestoresPaneSizes
        }
    }

    // MARK: - All modes

    var resizeGroup: some View {
        SettingsGroup("Resize", aside: "All modes") {
            SettingsRow("Window feedback", caption: "Resize Preview shows outlines until you release. Live Resize moves windows during the drag.") {
                Picker("Window feedback", selection: configurationBinding(\.resizeFeedbackMode)) {
                    Text("Resize Preview").tag(ResizeFeedbackMode.ghost)
                    Text("Live Resize").tag(ResizeFeedbackMode.live)
                }
                .settingsSegmented()
            }
            WindowMotionRow(model: model)
            SettingsRow("Divider width", caption: "A handle appears near a shared edge. Glass handles are 4 pt wider than this setting.") {
                LazyVGrid(columns: PictureChoice<EmptyView>.gridColumns, spacing: SettingsSpacing.s2) {
                    ForEach(DividerWidthChoice.allCases, id: \.self) { choice in
                        PictureChoice(choice.title, detail: "\(Int(choice.rawValue)) pt",
                                      isSelected: DividerWidthChoice.nearest(to: model.configuration.dividerThickness) == choice,
                                      action: { model.updateConfiguration { $0.dividerThickness = choice.rawValue } }) {
                            DividerChoiceThumbnail(thickness: choice.rawValue, overlayAppearance: model.configuration.overlayAppearance)
                        }
                    }
                }
                .frame(width: 396)
                .padding(.vertical, SettingsSpacing.s1)
            }
            tryDividerBlock
        } footer: {
            GroupFooter(
                help: "Drag the grip to try the width. The preview is drawn at real size and never moves your windows. Earlier values between 2 and 12 pt round to the nearest choice.",
                isAtDefault: model.configuration.resizeFeedbackMode == defaults.resizeFeedbackMode
                    && model.configuration.windowMotion == defaults.windowMotion
                    && model.configuration.dividerThickness == defaults.dividerThickness
            ) {
                model.updateConfiguration {
                    $0.resizeFeedbackMode = defaults.resizeFeedbackMode
                    $0.windowMotion = defaults.windowMotion
                    $0.dividerThickness = defaults.dividerThickness
                }
            }
        }
    }

    /// Try a divider keeps today's place under Divider width. Its title and caption sit on the row inset; the
    /// stage sits 6 pt inside the group, so its 12 pt corners stay concentric with the group's 18 pt corners.
    private var tryDividerBlock: some View {
        let stageInset = SettingsRadius.group - SettingsRadius.tile
        return VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
            VStack(alignment: .leading, spacing: 1) {
                SettingsSearchTitle("Try a divider")
                    .foregroundStyle(SettingsColor.text1)
                Text("Drawn at real size. It never moves your windows.")
                    .font(SettingsFont.caption)
                    .foregroundStyle(SettingsColor.text2)
            }
            .padding(.horizontal, SettingsMetrics.rowInset)
            DividerResizePreview(
                thickness: model.configuration.dividerThickness,
                feedback: model.configuration.resizeFeedbackMode,
                paneGap: model.configuration.bentoInnerGap,
                overlayAppearance: model.configuration.overlayAppearance,
                notesInset: SettingsMetrics.rowInset - stageInset
            )
            .padding(.horizontal, stageInset)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, SettingsMetrics.blockTopPadding)
        .padding(.bottom, SettingsMetrics.blockBottomPadding)
        .settingsSearchRow("Try a divider")
    }

    private var appearanceGroup: some View {
        SettingsGroup("Appearance", aside: "All modes") {
            SettingsRow("Use Liquid Glass", caption: "Tab bars, dividers, popups, the window switcher, the Layout Wheel, and the menu bar panel.") {
                Toggle("Use Liquid Glass", isOn: configurationBinding(\.overlayAppearance.useLiquidGlass))
                    .labelsHidden().toggleStyle(.switch)
            }
            glassTransparencyRow
        } footer: {
            GroupFooter(
                help: "Adjust from Opaque to Transparent. The default transparency is \(Self.percentText(OverlayAppearance.defaultTransparency)).",
                isAtDefault: model.configuration.overlayAppearance == defaults.overlayAppearance
            ) {
                model.updateConfiguration { $0.overlayAppearance = defaults.overlayAppearance }
            }
        }
    }

    /// Glass transparency: a continuous slider with its value at the right. Disabled while Liquid Glass is off.
    var glassTransparencyRow: some View {
        SettingsRow("Glass transparency",
                    caption: "Changes all glass except the Desktop Bar. Text stays readable at both ends, and the Tabbed curtain always hides inactive tabs. Reduce Transparency and Increase Contrast turn glass off.") {
            SettingsSlider("Glass transparency", value: configurationBinding(\.overlayAppearance.transparency), in: 0 ... 1,
                           ends: ("Opaque", "Transparent"), valueText: Self.percentText)
        }
        .disabled(!model.configuration.overlayAppearance.useLiquidGlass)
        .opacity(model.configuration.overlayAppearance.useLiquidGlass ? 1 : 0.5)
    }

    /// The Glass transparency value: "75%".
    nonisolated static func percentText(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    // MARK: - Bindings

    private func choiceBinding<Choice: RawRepresentable>(
        _ keyPath: WritableKeyPath<BetterTileConfiguration, Double>,
        nearest: @escaping (Double) -> Choice
    ) -> Binding<Choice> where Choice.RawValue == Double {
        Binding(get: { nearest(model.configuration[keyPath: keyPath]) },
                set: { choice in model.updateConfiguration { $0[keyPath: keyPath] = choice.rawValue } })
    }

    private func configurationBinding<Value>(
        _ keyPath: WritableKeyPath<BetterTileConfiguration, Value>
    ) -> Binding<Value> {
        Binding(get: { model.configuration[keyPath: keyPath] },
                set: { value in model.updateConfiguration { $0[keyPath: keyPath] = value } })
    }
}

/// The badges that follow a Window mode title: "This desktop" and "Default", 4 pt apart.
struct ModeBadges: View {
    let isThisDesktop: Bool
    let isDefault: Bool

    var body: some View {
        // Side by side when they fit. In a very narrow column they stack, so they never clip.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: SettingsSpacing.s1) { pills }
            VStack(alignment: .leading, spacing: SettingsSpacing.s1) { pills }
        }
    }

    @ViewBuilder private var pills: some View {
        if isThisDesktop { SettingsPill("This desktop", tint: .accentColor) }
        if isDefault { SettingsPill("Default") }
    }
}

private struct ModeThumbnail: View {
    let mode: LayoutMode
    let isSelected: Bool

    var body: some View {
        // 52 pt canvas, Regular: a 3.25 pt stroke. Accent when chosen, secondary label otherwise. Nothing else sits in the picture.
        LayoutGlyphView(.mode(mode), size: 52)
            .foregroundStyle(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
    }
}

/// Two sample windows with the real pane gap between them. Points are not scaled: a 12 pt setting draws a 12 pt gap.
private struct PaneGapSample: View {
    let gap: Double

    var body: some View {
        HStack(spacing: gap) {
            LayoutSampleWindow()
            LayoutSampleWindow()
        }
        .frame(width: 64, height: 40)
        .accessibilityHidden(true)
    }
}

/// The New window side picture: a 32 × 24 screen with the pane already there (filled) and the new window
/// (outlined, with a plus) on its side. Automatic shows the existing pane and a sparkle.
struct NewWindowSideGlyph: View {
    let side: BentoNewWindowSide

    /// The existing pane and the new window, in the 32 × 24 canvas. Nil for Automatic.
    static func panes(for side: BentoNewWindowSide) -> (existing: CGRect, new: CGRect)? {
        switch side {
        case .automatic: nil
        case .left: (CGRect(x: 16, y: 4, width: 12, height: 16), CGRect(x: 4, y: 4, width: 10, height: 16))
        case .right: (CGRect(x: 4, y: 4, width: 12, height: 16), CGRect(x: 18, y: 4, width: 10, height: 16))
        case .top: (CGRect(x: 4, y: 13, width: 24, height: 7), CGRect(x: 4, y: 4, width: 24, height: 7))
        case .bottom: (CGRect(x: 4, y: 4, width: 24, height: 7), CGRect(x: 4, y: 13, width: 24, height: 7))
        }
    }

    var body: some View {
        Canvas { context, _ in
            let stroke = StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
            var frame = context
            frame.opacity = 0.6
            frame.stroke(RoundedRectangle.settings(4).path(in: CGRect(x: 1, y: 1, width: 30, height: 22)),
                         with: .foreground, style: stroke)
            var filled = context
            filled.opacity = 0.45
            guard let panes = Self.panes(for: side) else {
                filled.fill(RoundedRectangle.settings(2).path(in: CGRect(x: 4, y: 4, width: 12, height: 16)), with: .foreground)
                var sparkle = Path()
                sparkle.addLines([CGPoint(x: 23, y: 7.5), CGPoint(x: 24.1, y: 10.1), CGPoint(x: 26.7, y: 11.2),
                                  CGPoint(x: 24.1, y: 12.3), CGPoint(x: 23, y: 15), CGPoint(x: 21.9, y: 12.3),
                                  CGPoint(x: 19.3, y: 11.2), CGPoint(x: 21.9, y: 10.1)])
                sparkle.closeSubpath()
                context.fill(sparkle, with: .foreground)
                return
            }
            filled.fill(RoundedRectangle.settings(2).path(in: panes.existing), with: .foreground)
            context.stroke(RoundedRectangle.settings(2).path(in: panes.new.insetBy(dx: 0.7, dy: 0.7)),
                           with: .foreground, style: stroke)
            var plus = Path()
            plus.move(to: CGPoint(x: panes.new.midX, y: panes.new.midY - 2.4))
            plus.addLine(to: CGPoint(x: panes.new.midX, y: panes.new.midY + 2.4))
            plus.move(to: CGPoint(x: panes.new.midX - 2.4, y: panes.new.midY))
            plus.addLine(to: CGPoint(x: panes.new.midX + 2.4, y: panes.new.midY))
            context.stroke(plus, with: .foreground, style: stroke)
        }
        .frame(width: 32, height: 24)
        .accessibilityHidden(true)
    }
}

extension BentoNewWindowSide {
    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .left: "Left"
        case .right: "Right"
        case .top: "Top"
        case .bottom: "Bottom"
        }
    }
}

private struct DividerChoiceThumbnail: View {
    let thickness: Double
    let overlayAppearance: OverlayAppearance

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                HStack(spacing: 20) {
                    LayoutSampleWindow()
                    LayoutSampleWindow()
                }
                .padding(6)
                DividerGrip(axis: .vertical, length: max(24, proxy.size.height - 12),
                            thickness: thickness, active: false, overlayAppearance: overlayAppearance)
            }
        }
    }
}

/// The same window drawing is used beside Pane gap and behind divider choices.
private struct LayoutSampleWindow: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 2) {
                ForEach(0 ..< 3) { index in
                    Circle()
                        .fill([SettingsColor.pink, SettingsColor.orange, SettingsColor.green][index].opacity(0.8))
                        .frame(width: 3, height: 3)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .frame(height: 12)
            .background(SettingsColor.fill)
            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle.settings(SettingsRadius.mini)
                    .fill(.secondary.opacity(0.25)).frame(height: 3)
                RoundedRectangle.settings(SettingsRadius.mini)
                    .fill(.secondary.opacity(0.15)).frame(height: 3)
                    .padding(.trailing, 7)
            }
            .padding(.horizontal, 4)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SettingsColor.controlBackground)
        .clipShape(.settings(SettingsRadius.mini))
        .overlay(RoundedRectangle.settings(SettingsRadius.mini).strokeBorder(SettingsColor.controlBorder, lineWidth: 0.5))
    }
}

private extension LayoutMode {
    var explanation: String {
        switch self {
        case .manual: "Use macOS windows with BetterTile snapping."
        case .linked: "Adjacent snapped windows share resize boundaries."
        case .bento: "Windows join a stable split layout that adapts as windows change."
        case .tabbed: "Group windows in resizable panes with tabs. Turn off Stage Manager."
        }
    }
}
