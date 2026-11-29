// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

struct ZoneSettings: View {
    @Bindable var model: BetterTileModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedArea: SnapArea = .topLeft
    @State private var showsCustomActivation: Bool
    @State private var reachAdjustment: String?

    init(model: BetterTileModel, showsCustomActivation: Bool = false, reachAdjustment: String? = nil) {
        self.model = model
        _showsCustomActivation = State(initialValue: showsCustomActivation)
        _reachAdjustment = State(initialValue: reachAdjustment)
    }

    var body: some View {
        Form {
            Section {
                SettingsRow("Drag snapping", caption: "Hold Option (⌥) while dragging to skip snapping.") {
                    Toggle("Drag snapping", isOn: configurationBinding(\.snappingEnabled))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            } footer: {
                Text("Your zone actions stay saved when Drag snapping is disabled.")
            }
            if !model.configuration.macOSTilingRecommendationAcknowledged {
                Section {
                    HStack(alignment: .top, spacing: SettingsSpacing.s3) {
                        Label("macOS tiling also reacts to drags. Turn it off if both previews appear.",
                              systemImage: "info.circle")
                            .font(SettingsFont.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: SettingsSpacing.s2)
                        Button("Desktop & Dock…") {
                            guard let url = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") else { return }
                            NSWorkspace.shared.open(url)
                        }
                        Button("Dismiss") {
                            model.updateConfiguration { $0.macOSTilingRecommendationAcknowledged = true }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !model.configuration.snappingEnabled {
                Section {
                    HStack {
                        Label("Drag snapping is off. Edits stay saved until you turn it on.", systemImage: "info.circle")
                            .font(SettingsFont.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Turn On") { model.updateConfiguration { $0.snappingEnabled = true } }
                    }
                }
            }
            Section {
                SnapZoneDiagram(selectedArea: $selectedArea, bindings: model.configuration.snapAreaBindings,
                                edgeWidth: activation.edge, cornerExtension: activation.cornerExtension)
                    .frame(minHeight: 360)
                HStack(alignment: .center, spacing: SettingsSpacing.s4) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(selectedArea.title).font(.headline)
                        Text(selectedAction.map { "Window placement: \($0.title)" } ?? "Disabled")
                            .font(SettingsFont.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Action for \(selectedArea.title)", selection: snapActionBinding(selectedArea)) {
                        Label("Disabled", systemImage: "minus.rectangle").tag(nil as WindowAction?)
                        ForEach(WindowAction.snapAssignableActions) { action in
                            Label { Text(action.title) } icon: { WindowActionGlyph.image(for: action) }
                                .tag(Optional(action))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 250)
                }
            } header: {
                HStack {
                    Text("Screen edge actions")
                    Spacer()
                    Button("Reset to Default") {
                        model.updateConfiguration { $0.snapAreaBindings = BetterTileConfiguration.defaultSnapAreaBindings }
                    }
                }
            } footer: {
                Text("Assignments apply across displays. Hold Option (⌥) while dragging to skip snapping. The accent marker shows where to drag. The window shows the resulting placement.")
            }
            activationControls
            Section("Window top") {
                Toggle("Double-click the top of a window to maximize or restore",
                       isOn: configurationBinding(\.doubleClickTitleBarToMaximize))
                Text("Choose Maximize in System Settings › Desktop & Dock for native handling, or Do Nothing to let BetterTile provide maximize and restore.")
                    .font(SettingsFont.caption)
                    .foregroundStyle(.secondary)
            }
            StatusMessage(model: model)
        }
        .modifier(SettingsFormPresentation())
    }

    private var activation: SnapZoneActivation {
        .init(edge: model.configuration.snapEdgeActivationDistance,
              cornerExtension: model.configuration.snapCornerActivationSize)
    }

    private var selectedPreset: SnapZonePreset? {
        showsCustomActivation ? nil : SnapZonePreset.matching(activation)
    }

    /// Chooses a preset, or Custom for nil. Custom keeps the current values and shows the steppers.
    private func chooseActivation(_ preset: SnapZonePreset?) {
        reachAdjustment = nil
        showsCustomActivation = preset == nil
        if let preset { setActivation(preset.activation) }
    }

    private var activationControls: some View {
        Section {
            SettingsRow("Activation area", caption: activationSentence) {
                SnapActivationChoices(selectedPreset: selectedPreset, choose: chooseActivation)
                .padding(.vertical, SettingsSpacing.s2)
            }
            if selectedPreset == nil {
                VStack(spacing: 0) {
                    StepperRow("Edge width", caption: "Distance from a screen edge. 1 to 40 pt.",
                               value: Binding(get: { activation.edge }, set: { changeEdge($0) }),
                               in: SnapZoneDetector.edgeActivationRange, unit: "pt")
                    Divider().padding(.horizontal, SettingsSpacing.s3)
                    StepperRow("Corner reach", caption: reachCaption,
                               value: Binding(get: { activation.reach }, set: {
                        showsCustomActivation = true
                        reachAdjustment = nil
                        setActivation(activation.settingReach($0))
                    }), in: activation.reachRange, unit: "pt")
                }
                .clipped()
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        } footer: {
            Text("Same on every display.")
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: selectedPreset == nil)
    }

    /// Whole points, as the steppers show them. A hand-edited fractional value is kept, only rounded here.
    static func points(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }

    /// The note after an edge change moved corner reach. Nil when the reach shown in whole points did not change.
    static func reachAdjustment(from previous: Double, to next: Double) -> String? {
        guard points(next) != points(previous) else { return nil }
        return "Corner reach \(next > previous ? "rose" : "fell") to \(points(next)) pt."
    }

    /// The live values, so the row explains itself without the diagram above it. It states the zone
    /// geometry only: a zone whose action is Disabled still has this size.
    private var activationSentence: String {
        "Edge zones are \(Self.points(activation.edge)) pt wide. "
            + "Corner zones are \(Self.points(activation.reach)) × \(Self.points(activation.reach)) pt."
    }

    private var reachCaption: String {
        let range = activation.reachRange
        let caption = "Side of each corner square. \(Self.points(range.lowerBound)) to "
            + "\(Self.points(range.upperBound)) pt at this edge width."
        return reachAdjustment.map { caption + " " + $0 } ?? caption
    }

    private func changeEdge(_ edge: Double) {
        showsCustomActivation = true
        let previous = activation
        let next = previous.settingEdge(edge)
        reachAdjustment = Self.reachAdjustment(from: previous.reach, to: next.reach)
        setActivation(next)
    }

    private func setActivation(_ value: SnapZoneActivation) {
        model.updateConfiguration {
            $0.snapEdgeActivationDistance = value.edge
            $0.snapCornerActivationSize = value.cornerExtension
        }
    }

    private var selectedAction: WindowAction? {
        model.configuration.snapAreaBindings.first(where: { $0.area == selectedArea })?.action
    }

    private func snapActionBinding(_ area: SnapArea) -> Binding<WindowAction?> {
        Binding(get: { model.configuration.snapAreaBindings.first(where: { $0.area == area })?.action }, set: { action in
            model.updateConfiguration { configuration in
                guard let index = configuration.snapAreaBindings.firstIndex(where: { $0.area == area }) else { return }
                configuration.snapAreaBindings[index].action = action
            }
        })
    }

    private func configurationBinding<Value>(_ keyPath: WritableKeyPath<BetterTileConfiguration, Value>) -> Binding<Value> {
        Binding(get: { model.configuration[keyPath: keyPath] }, set: { value in
            model.updateConfiguration { $0[keyPath: keyPath] = value }
        })
    }
}

/// A small screen for one Activation area preset: a menu bar, crisp edge bands and soft corner
/// squares. The bands are exaggerated so the presets compare at a glance; the caption gives the
/// exact values. Grey until chosen, then the accent colour.
struct SnapActivationScreen: View {
    let preset: SnapZonePreset
    let isSelected: Bool

    @Environment(\.displayScale) private var displayScale

    /// Each picture is 96 × 60 pt. `PictureChoice` pads each choice for its selection ring, so the
    /// spacing subtracts that padding to leave 12 pt between the pictures themselves.
    static let pictureWidth: CGFloat = 96
    static let choiceSpacing = SettingsSpacing.s3 - 2 * PictureChoiceMetrics.padding
    static let rowWidth = 4 * (pictureWidth + 2 * PictureChoiceMetrics.padding) + 3 * choiceSpacing
    /// The rounding of each corner square's inner corner, the one that faces the middle of the screen.
    static let cornerRadius: CGFloat = 2
    /// The menu bar reaches below the widest edge band, so every preset still reads as a screen.
    static let menuBarHeight: CGFloat = 8

    /// Edge band and corner square sizes in points. Each preset is larger than the one before.
    nonisolated static func bands(for preset: SnapZonePreset) -> (edge: CGFloat, corner: CGFloat) {
        switch preset {
        case .narrow: (1.5, 11)
        case .standard: (2.5, 15)
        case .wide: (5, 22)
        }
    }

    var body: some View {
        Canvas { context, size in
            // Whole device pixels keep the bands crisp on 1x and Retina displays.
            let scale = max(displayScale, 1)
            func snapped(_ value: CGFloat) -> CGFloat { max(1, (value * scale).rounded()) / scale }
            let (edgeSize, cornerSize) = Self.bands(for: preset)
            let edge = snapped(edgeSize)
            let corner = snapped(cornerSize)
            let width = size.width, height = size.height
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [SettingsColor.snapScreenTop, SettingsColor.snapScreenBottom]),
                startPoint: .zero, endPoint: CGPoint(x: width, y: height)))
            // The menu bar sits between the top corner squares and under the top band.
            let menuBar = CGRect(x: corner, y: edge, width: width - 2 * corner,
                                 height: max(0, snapped(Self.menuBarHeight) - edge))
            context.fill(Path(menuBar), with: .color(SettingsColor.snapScreenMenuBar))
            // Slightly below full accent, so the selection ring stays the strongest line.
            let line: Color = isSelected ? .accentColor.opacity(0.8) : SettingsColor.snapZoneLine
            // The chosen picture's corner squares carry more colour, so its thin bands read as
            // zones and not as a second outline inside the selection ring.
            let soft: Color = isSelected ? .accentColor.opacity(0.45) : SettingsColor.snapZoneFill
            let squares: [(CGRect, inner: UnitPoint)] = [
                (CGRect(x: 0, y: 0, width: corner, height: corner), .bottomTrailing),
                (CGRect(x: width - corner, y: 0, width: corner, height: corner), .bottomLeading),
                (CGRect(x: 0, y: height - corner, width: corner, height: corner), .topTrailing),
                (CGRect(x: width - corner, y: height - corner, width: corner, height: corner), .topLeading),
            ]
            let r = Self.cornerRadius
            for (rect, inner) in squares {
                let shape = UnevenRoundedRectangle(
                    topLeadingRadius: inner == .topLeading ? r : 0, bottomLeadingRadius: inner == .bottomLeading ? r : 0,
                    bottomTrailingRadius: inner == .bottomTrailing ? r : 0, topTrailingRadius: inner == .topTrailing ? r : 0,
                    style: .continuous)
                context.fill(shape.path(in: rect), with: .color(soft))
            }
            for band in [
                CGRect(x: corner, y: 0, width: width - 2 * corner, height: edge),
                CGRect(x: corner, y: height - edge, width: width - 2 * corner, height: edge),
                CGRect(x: 0, y: corner, width: edge, height: height - 2 * corner),
                CGRect(x: width - edge, y: corner, width: edge, height: height - 2 * corner),
            ] { context.fill(Path(band), with: .color(line)) }
        }
        .reportsSnapActivationPictureFrame()
        .accessibilityHidden(true)
    }
}

/// The Activation area's four picture choices: Narrow, Standard, Wide and Custom.
struct SnapActivationChoices: View {
    let selectedPreset: SnapZonePreset?
    let choose: (SnapZonePreset?) -> Void

    static let coordinateSpace = "SnapActivationChoices"

    var body: some View {
        HStack(alignment: .top, spacing: SnapActivationScreen.choiceSpacing) {
            ForEach(SnapZonePreset.allCases) { preset in
                PictureChoice(preset.title, isSelected: selectedPreset == preset, action: { choose(preset) }) {
                    SnapActivationScreen(preset: preset, isSelected: selectedPreset == preset)
                }
            }
            PictureChoice("Custom", isSelected: selectedPreset == nil, action: { choose(nil) }) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 18))
                    .foregroundStyle(selectedPreset == nil ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .reportsSnapActivationPictureFrame()
                    .accessibilityHidden(true)
            }
        }
        .frame(width: SnapActivationScreen.rowWidth)
        .coordinateSpace(.named(Self.coordinateSpace))
    }
}

/// Where each picture is drawn inside `SnapActivationChoices`. Tests read it to check the real size.
struct SnapActivationPictureFrames: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value += nextValue() }
}

private extension View {
    func reportsSnapActivationPictureFrame() -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key: SnapActivationPictureFrames.self,
                                   value: [proxy.frame(in: .named(SnapActivationChoices.coordinateSpace))])
        })
    }
}

enum SnapZonePreviewGeometry {
    static let display = DisplaySnapshot(
        id: DisplayID(rawValue: "snap-zone-preview"),
        frame: BTRect(x: 0, y: 0, width: 1600, height: 1000),
        visibleFrame: BTRect(x: 0, y: 0, width: 1600, height: 1000),
        isMain: true
    )
    static let window = WindowSnapshot(
        id: WindowID(rawValue: "snap-zone-preview"),
        processIdentifier: 0,
        frame: BTRect(x: 480, y: 300, width: 640, height: 400),
        displayID: display.id
    )

    static func placement(for action: WindowAction?) -> NormalizedRect? {
        guard let action,
              let frame = StandardActionEngine().targetFrame(
                  for: action,
                  window: window,
                  display: display
              )
        else { return nil }
        return NormalizedRect(frame: frame, in: display.visibleFrame)
    }

    static func marker(for area: SnapArea, in size: CGSize) -> CGRect {
        let corner: CGFloat = 22
        let edge: CGFloat = 7
        switch area {
        case .topLeft: return CGRect(x: 0, y: 0, width: corner, height: corner)
        case .topRight: return CGRect(x: size.width - corner, y: 0, width: corner, height: corner)
        case .bottomLeft: return CGRect(x: 0, y: size.height - corner, width: corner, height: corner)
        case .bottomRight: return CGRect(x: size.width - corner, y: size.height - corner, width: corner, height: corner)
        case .top: return CGRect(x: 20, y: 0, width: size.width - 40, height: edge)
        case .bottom: return CGRect(x: 20, y: size.height - edge, width: size.width - 40, height: edge)
        case .left: return CGRect(x: 0, y: 20, width: edge, height: size.height - 40)
        case .right: return CGRect(x: size.width - edge, y: 20, width: edge, height: size.height - 40)
        }
    }

    /// The band the Snap Zones diagram draws for one area.
    static func activationBand(
        for area: SnapArea, in size: CGSize, edgeWidth: Double, cornerExtension: Double
    ) -> CGRect {
        SnapActivationBands.diagram(width: size.width, edgeWidth: edgeWidth, cornerExtension: cornerExtension,
                                    selectedArea: nil)
            .band(for: area, in: size)
    }

    static func trigger(for area: SnapArea) -> NormalizedRect {
        switch area {
        case .topLeft: .init(x: 0, y: 0, width: 0.3, height: 0.36)
        case .top: .init(x: 0.3, y: 0, width: 0.4, height: 0.12)
        case .topRight: .init(x: 0.7, y: 0, width: 0.3, height: 0.36)
        case .left: .init(x: 0, y: 0.36, width: 0.12, height: 0.28)
        case .right: .init(x: 0.88, y: 0.36, width: 0.12, height: 0.28)
        case .bottomLeft: .init(x: 0, y: 0.64, width: 0.3, height: 0.36)
        case .bottom: .init(x: 0.3, y: 0.88, width: 0.4, height: 0.12)
        case .bottomRight: .init(x: 0.7, y: 0.64, width: 0.3, height: 0.36)
        }
    }
}

struct SnapZoneLayout {
    var width: CGFloat
    var isWide: Bool { width >= 620 }
    var columns: Int { width >= 300 ? 2 : 1 }
    var monitorWidth: CGFloat { max(1, min(480, isWide ? width - 280 : width)) }
    var height: CGFloat {
        monitorWidth / 1.6 + (isWide ? 156 : CGFloat(8 / columns) * 76 + 8) + 36
    }
}

private struct SnapZoneDiagram: View {
    @Binding var selectedArea: SnapArea
    let bindings: [SnapAreaBinding]
    let edgeWidth: Double
    let cornerExtension: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var availableWidth: CGFloat = 640

    var body: some View {
        GeometryReader { proxy in
            let layout = SnapZoneLayout(width: proxy.size.width)
            VStack(spacing: 16) {
                if layout.isWide {
                    Grid(horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow {
                            zoneControl(.topLeft).frame(width: 128)
                            zoneControl(.top).frame(width: layout.monitorWidth)
                            zoneControl(.topRight).frame(width: 128)
                        }
                        GridRow {
                            zoneControl(.left).frame(width: 128)
                            screen.frame(width: layout.monitorWidth, height: layout.monitorWidth / 1.6)
                            zoneControl(.right).frame(width: 128)
                        }
                        GridRow {
                            zoneControl(.bottomLeft).frame(width: 128)
                            zoneControl(.bottom).frame(width: layout.monitorWidth)
                            zoneControl(.bottomRight).frame(width: 128)
                        }
                    }
                } else {
                    screen.frame(width: layout.monitorWidth, height: layout.monitorWidth / 1.6)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: layout.columns), spacing: 8) {
                        ForEach(SnapArea.allCases) { zoneControl($0) }
                    }
                }
                HStack(spacing: 16) {
                    Label("Drag here", systemImage: "arrow.up.left")
                        .foregroundStyle(Color.accentColor)
                    Label("Window placement", systemImage: "rectangle")
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(height: SnapZoneLayout(width: availableWidth).height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
    }

    private func select(_ area: SnapArea) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { selectedArea = area }
    }

    private func zoneControl(_ area: SnapArea) -> some View {
        let assignedAction = assignment(for: area)
        return Button { select(area) } label: {
            HStack(spacing: 8) {
                if let assignedAction {
                    WindowActionGlyph(action: assignedAction)
                } else {
                    Image(systemName: "minus.rectangle")
                        .font(.system(size: 20))
                        .frame(width: 30, height: 26)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(area.shortTitle)
                        .font(.system(size: 12, weight: .medium))
                    Text(assignedAction?.title ?? "Disabled")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 68, maxHeight: 68,
                   alignment: area == .top || area == .bottom ? .center : .leading)
            .background(
                selectedArea == area ? Color.accentColor.opacity(0.13) : Color.clear,
                in: RoundedRectangle.settings(SettingsRadius.inner)
            )

        }
        .buttonStyle(ZonePickerButtonStyle(isSelected: selectedArea == area))
        .accessibilityLabel(area.title)
        .accessibilityValue(assignedAction?.title ?? "Disabled")
        .accessibilityAddTraits(selectedArea == area ? .isSelected : [])
    }

    private var screen: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let content = CGRect(origin: .zero, size: size).insetBy(dx: 14, dy: 14)
            ZStack(alignment: .topLeading) {
                RoundedRectangle.settings(SettingsRadius.inner)
                    .fill(.background.opacity(0.5))
                    .overlay(RoundedRectangle.settings(SettingsRadius.inner).stroke(.secondary.opacity(0.5), lineWidth: 1.5))

                if let action = assignment(for: selectedArea),
                   let placement = SnapZonePreviewGeometry.placement(for: action) {
                    RoundedRectangle.settings(SettingsRadius.mini)
                        .fill(Color.accentColor.opacity(0.1))
                        .overlay(RoundedRectangle.settings(SettingsRadius.mini).stroke(.secondary.opacity(0.7), lineWidth: 1))
                        .overlay { WindowActionGlyph(action: action) }
                        .frame(width: content.width * placement.width, height: content.height * placement.height)
                        .offset(x: content.minX + content.width * placement.x,
                                y: content.minY + content.height * placement.y)
                        .allowsHitTesting(false)
                }

                SnapActivationBands.diagram(width: size.width, edgeWidth: edgeWidth, cornerExtension: cornerExtension,
                                            selectedArea: selectedArea)

                // Generous selection targets are separate from the small edge
                // markers. Neither changes the actual snap detector.
                ForEach(SnapArea.allCases) { area in
                    let trigger = SnapZonePreviewGeometry.trigger(for: area)
                    Button { select(area) } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: size.width * trigger.width, height: size.height * trigger.height)
                    .offset(x: size.width * trigger.x, y: size.height * trigger.y)
                    .accessibilityLabel("Select \(area.title)")
                    .accessibilityAddTraits(selectedArea == area ? .isSelected : [])
                }
            }
            .clipShape(.settings(SettingsRadius.inner))
            .overlay(alignment: .bottom) {
                Capsule().fill(.secondary).frame(width: size.width * 0.4, height: 2).offset(y: 6)
            }
        }
    }

    private func assignment(for area: SnapArea) -> WindowAction? {
        bindings.first(where: { $0.area == area })?.action
    }
}

/// The selector button for one snap area on the Snap Zones page.
struct ZonePickerButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        ZoneFace(label: configuration.label, isPressed: configuration.isPressed, isSelected: isSelected)
    }

    private struct ZoneFace: View {
        let label: Configuration.Label
        let isPressed: Bool
        let isSelected: Bool
        @State private var isHovered = false
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let outline = RoundedRectangle.settings(SettingsRadius.inner)
            let edge: Color = isSelected || isHovered
                ? .accentColor
                : MenuChromePalette.cardBorder(for: colorScheme, increasedContrast: contrast == .increased)
            label
                .background {
                    ZStack {
                        outline.fill(MenuChromePalette.raisedSurface(for: colorScheme))
                        outline.fill(ChromeButtonFeedback.tint(pressed: isPressed, hovered: isHovered))
                    }
                }
                .overlay { outline.strokeBorder(edge, lineWidth: isSelected ? 2 : 1) }
                .onHover { isHovered = $0 }
                .animation(ChromeButtonFeedback.hoverAnimation(reduceMotion: reduceMotion), value: isHovered)
                .animation(ChromeButtonFeedback.pressAnimation(reduceMotion: reduceMotion), value: isPressed)
        }
    }
}

struct SnapActivationBands: View {
    let edge: CGFloat
    let reach: CGFloat
    let selectedArea: SnapArea?

    /// The diagram's bands at display scale. An edge band is at least 4 points thick so that it stays visible.
    nonisolated static func diagram(
        width: CGFloat, edgeWidth: Double, cornerExtension: Double, selectedArea: SnapArea?
    ) -> Self {
        let scale = width / SnapZonePreviewGeometry.display.frame.size.width
        return Self(edge: max(4, edgeWidth * scale), reach: (edgeWidth + cornerExtension) * scale,
                    selectedArea: selectedArea)
    }

    var body: some View {
        GeometryReader { proxy in
            ForEach(SnapArea.allCases) { area in
                let rect = band(for: area, in: proxy.size)
                RoundedRectangle.settings(SettingsRadius.mini)
                    .fill(Color.accentColor.opacity(opacity(for: area)))
                    .overlay {
                        if selectedArea == area {
                            RoundedRectangle.settings(SettingsRadius.mini)
                                .strokeBorder(Color.accentColor, lineWidth: 1)
                        }
                    }
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func opacity(for area: SnapArea) -> Double {
        if selectedArea == area { return 0.9 }
        let corner = ![SnapArea.top, .bottom, .left, .right].contains(area)
        if selectedArea == nil { return corner ? 0.35 : 0.8 }
        // A dimmed corner stays visible next to the selected zone, so corner size still reads.
        return corner ? 0.22 : 0.18
    }

    /// A corner is never thinner than the edge band beside it, as on a real display.
    nonisolated func band(for area: SnapArea, in size: CGSize) -> CGRect {
        let limit = min(size.width, size.height) / 2
        let edge = min(limit, edge)
        let corner = min(limit, max(edge, reach))
        switch area {
        case .topLeft: return CGRect(x: 0, y: 0, width: corner, height: corner)
        case .topRight: return CGRect(x: size.width - corner, y: 0, width: corner, height: corner)
        case .bottomLeft: return CGRect(x: 0, y: size.height - corner, width: corner, height: corner)
        case .bottomRight: return CGRect(x: size.width - corner, y: size.height - corner, width: corner, height: corner)
        case .top: return CGRect(x: corner, y: 0, width: size.width - 2 * corner, height: edge)
        case .bottom: return CGRect(x: corner, y: size.height - edge, width: size.width - 2 * corner, height: edge)
        case .left: return CGRect(x: 0, y: corner, width: edge, height: size.height - 2 * corner)
        case .right: return CGRect(x: size.width - edge, y: corner, width: edge, height: size.height - 2 * corner)
        }
    }
}

private extension SnapArea {
    var shortTitle: String {
        switch self {
        case .topLeft: "Top left"
        case .top: "Top"
        case .topRight: "Top right"
        case .left: "Left"
        case .right: "Right"
        case .bottomLeft: "Bottom left"
        case .bottom: "Bottom"
        case .bottomRight: "Bottom right"
        }
    }
}
