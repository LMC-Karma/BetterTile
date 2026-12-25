// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// The Snap Zones settings page.
struct ZoneSettings: View {
    @Bindable var model: BetterTileModel
    private let showsCustomActivation: Bool
    private let reachAdjustment: String?
    private let openSystemSettings: @MainActor (URL) -> Void

    /// - Parameter openSystemSettings: Opens a System Settings pane. Tests pass a recorder.
    init(
        model: BetterTileModel,
        showsCustomActivation: Bool = false,
        reachAdjustment: String? = nil,
        openSystemSettings: @escaping @MainActor (URL) -> Void = { _ = NSWorkspace.shared.open($0) }
    ) {
        self.model = model
        self.showsCustomActivation = showsCustomActivation
        self.reachAdjustment = reachAdjustment
        self.openSystemSettings = openSystemSettings
    }

    var body: some View {
        ScrollView {
            ZoneSettingsPage(model: model, showsCustomActivation: showsCustomActivation,
                             reachAdjustment: reachAdjustment, openSystemSettings: openSystemSettings)
                .padding(SettingsSpacing.s6)
        }
        .font(SettingsFont.body)
    }
}

extension ZoneSettings {
    /// System Settings › Desktop & Dock, where macOS tiling is turned off.
    static let desktopAndDockSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")!

    /// Whole points, as the steppers show them. A hand-edited fractional value is kept, only rounded here.
    static func points(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }

    /// The note after an edge change moved corner reach. Nil when the reach shown in whole points did not change.
    static func reachAdjustment(from previous: Double, to next: Double) -> String? {
        guard points(next) != points(previous) else { return nil }
        return "Corner reach \(next > previous ? "rose" : "fell") to \(points(next)) pt."
    }

    /// The values after an Edge width edit, and the note to show when the edit moved corner reach.
    static func editingEdge(_ edge: Double, from previous: SnapZoneActivation)
        -> (activation: SnapZoneActivation, note: String?) {
        let next = previous.settingEdge(edge)
        return (next, reachAdjustment(from: previous.reach, to: next.reach))
    }

    /// Sets one zone's action. Nil disables the zone.
    static func assign(_ action: WindowAction?, to area: SnapArea, in configuration: inout BetterTileConfiguration) {
        guard let index = configuration.snapAreaBindings.firstIndex(where: { $0.area == area }) else { return }
        configuration.snapAreaBindings[index].action = action
    }

    /// Restores the eight default zone actions. Drag snapping and the Activation area stay as they are.
    static func resetZoneActions(_ configuration: inout BetterTileConfiguration) {
        configuration.snapAreaBindings = BetterTileConfiguration.defaultSnapAreaBindings
    }

    /// True when every zone has its default action, whatever the stored order.
    static func zoneActionsAreAtDefault(_ configuration: BetterTileConfiguration) -> Bool {
        Set(configuration.snapAreaBindings) == Set(BetterTileConfiguration.defaultSnapAreaBindings)
            && configuration.snapAreaBindings.count == BetterTileConfiguration.defaultSnapAreaBindings.count
    }
}

/// The Snap Zones page content, without its scroll view.
struct ZoneSettingsPage: View {
    @Bindable var model: BetterTileModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedArea: SnapArea = .topLeft
    @State private var showsCustomActivation: Bool
    @State private var reachAdjustment: String?
    private let openSystemSettings: @MainActor (URL) -> Void

    init(
        model: BetterTileModel,
        showsCustomActivation: Bool,
        reachAdjustment: String?,
        openSystemSettings: @escaping @MainActor (URL) -> Void
    ) {
        self.model = model
        self.openSystemSettings = openSystemSettings
        _showsCustomActivation = State(initialValue: showsCustomActivation)
        _reachAdjustment = State(initialValue: reachAdjustment)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s5) {
            notices.settingsSearchRecedes()
            SettingsGroup(searchTitle: "Snapping") {
                SettingsRow("Drag snapping", caption: "Hold Option (⌥) while dragging to skip snapping.") {
                    Toggle("Drag snapping", isOn: configurationBinding(\.snappingEnabled))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            } footer: {
                GroupFooter(help: "Your zone actions stay saved when Drag snapping is disabled.")
            }
            screenEdgeActions
            activationControls
            SettingsGroup("Window top") {
                SettingsRow("Double-click the top of a window to maximize or restore",
                            caption: "Choose Maximize in System Settings › Desktop & Dock for native handling, or Do Nothing to let BetterTile provide maximize and restore.") {
                    Toggle("Double-click the top of a window to maximize or restore",
                           isOn: configurationBinding(\.doubleClickTitleBarToMaximize))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
            StatusMessage(model: model)
        }
        .settingsSearchOpens($showsCustomActivation) { reveals, _ in reveals.contains(.customActivation) ? true : nil }
    }

    /// The page's notices, at the top above Drag snapping: the macOS tiling advice until it is dismissed,
    /// and a reminder while Drag snapping is off.
    @ViewBuilder private var notices: some View {
        if !model.configuration.macOSTilingRecommendationAcknowledged {
            NoticeBanner(.info, title: "macOS tiling also reacts to drags",
                         message: "Turn it off if both previews appear.",
                         action: .init(title: "Desktop & Dock…") { openSystemSettings(ZoneSettings.desktopAndDockSettingsURL) },
                         secondaryAction: .init(title: "Dismiss") {
                model.updateConfiguration { $0.macOSTilingRecommendationAcknowledged = true }
            })
        }
        if !model.configuration.snappingEnabled {
            NoticeBanner(.warning, title: "Drag snapping is off",
                         message: "Edits stay saved until you turn it on.",
                         action: .init(title: "Turn On", isPrimary: true) {
                model.updateConfiguration { $0.snappingEnabled = true }
            })
        }
    }

    private var screenEdgeActions: some View {
        SettingsGroup("Screen edge actions") {
            SnapZoneDiagram(selectedArea: $selectedArea, bindings: model.configuration.snapAreaBindings,
                            edgeWidth: activation.edge, cornerExtension: activation.cornerExtension)
                .padding(SettingsMetrics.groupEdgeInset)
            HStack(alignment: .center, spacing: SettingsSpacing.s4) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(selectedArea.title)
                        .font(SettingsFont.headline)
                        .foregroundStyle(SettingsColor.text1)
                    Text(selectedAction.map { "Window placement: \($0.title)" } ?? "Disabled")
                        .font(SettingsFont.caption)
                        .foregroundStyle(SettingsColor.text2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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
            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
            .padding(.horizontal, SettingsMetrics.rowInset)
            .frame(minHeight: SettingsMetrics.rowMinHeight)
        } footer: {
            GroupFooter(
                help: "Assignments apply across displays. Hold Option (⌥) while dragging to skip snapping. The accent marker shows where to drag. The window shows the resulting placement.",
                isAtDefault: ZoneSettings.zoneActionsAreAtDefault(model.configuration)
            ) {
                model.updateConfiguration(ZoneSettings.resetZoneActions)
            }
        }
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
        SettingsGroup("Activation area") {
            // The pictures need the row's full width, so they sit under the title and caption.
            VStack(alignment: .leading, spacing: SnapActivationChoices.captionSpacing) {
                VStack(alignment: .leading, spacing: SnapActivationChoices.titleSpacing) {
                    Text("Activation area")
                        .font(SettingsFont.body)
                        .foregroundStyle(SettingsColor.text1)
                    Text(activationSentence)
                        .font(SettingsFont.caption)
                        .foregroundStyle(SettingsColor.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SnapActivationChoices(selectedPreset: selectedPreset, choose: chooseActivation)
            }
            .padding(SnapActivationChoices.blockInsets)
            .frame(maxWidth: .infinity, alignment: .leading)
            if selectedPreset == nil {
                VStack(spacing: 0) {
                    StepperRow("Edge width", caption: "Distance from a screen edge. 1 to 40 pt.",
                               value: Binding(get: { activation.edge }, set: { changeEdge($0) }),
                               in: SnapZoneDetector.edgeActivationRange, unit: "pt")
                    SettingsSeparator()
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
            GroupFooter(help: "Same on every display.")
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: selectedPreset == nil)
    }

    /// The live values, so the row explains itself without the diagram above it. It states the zone
    /// geometry only: a zone whose action is Disabled still has this size.
    private var activationSentence: String {
        "Edge zones are \(ZoneSettings.points(activation.edge)) pt wide. "
            + "Corner zones are \(ZoneSettings.points(activation.reach)) × \(ZoneSettings.points(activation.reach)) pt."
    }

    private var reachCaption: String {
        let range = activation.reachRange
        let caption = "Side of each corner square. \(ZoneSettings.points(range.lowerBound)) to "
            + "\(ZoneSettings.points(range.upperBound)) pt at this edge width."
        return reachAdjustment.map { caption + " " + $0 } ?? caption
    }

    private func changeEdge(_ edge: Double) {
        showsCustomActivation = true
        let edit = ZoneSettings.editingEdge(edge, from: activation)
        reachAdjustment = edit.note
        setActivation(edit.activation)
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
            model.updateConfiguration { ZoneSettings.assign(action, to: area, in: &$0) }
        })
    }

    private func configurationBinding<Value>(_ keyPath: WritableKeyPath<BetterTileConfiguration, Value>) -> Binding<Value> {
        Binding(get: { model.configuration[keyPath: keyPath] }, set: { value in
            model.updateConfiguration { $0[keyPath: keyPath] = value }
        })
    }
}

/// A small screen for one Activation area preset: crisp edge bands and soft corner squares, with no
/// menu bar. The bands are exaggerated so the presets compare at a glance; the caption gives the
/// exact values. Grey until chosen, then the accent colour.
struct SnapActivationScreen: View {
    let preset: SnapZonePreset
    let isSelected: Bool

    @Environment(\.displayScale) private var displayScale

    /// Each picture is 104 × 66 pt, with the screen inset 4 pt inside it.
    static let pictureSize = CGSize(width: 104, height: 66)
    static let screenInset: CGFloat = 4
    /// Each tile is the picture plus its `PictureChoice` padding.
    static let tileWidth = pictureSize.width + 2 * PictureChoiceMetrics.padding
    /// Space between two tiles.
    static let choiceSpacing = SettingsSpacing.s2
    static let rowWidth = 4 * tileWidth + 3 * choiceSpacing
    /// The rounding of each corner square's inner corner, the one that faces the middle of the screen.
    static let cornerRadius: CGFloat = 2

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
        .clipShape(.settings(SettingsRadius.pane))
        .padding(Self.screenInset)
        .reportsSnapActivationPictureFrame()
        .accessibilityHidden(true)
    }
}

/// The Activation area's four picture choices: Narrow, Standard, Wide and Custom.
struct SnapActivationChoices: View {
    let selectedPreset: SnapZonePreset?
    let choose: (SnapZonePreset?) -> Void

    static let coordinateSpace = "SnapActivationChoices"
    /// Space between the row title and its caption, as in `SettingsRow`.
    static let titleSpacing: CGFloat = 1
    /// Space between the caption and the pictures.
    static let captionSpacing: CGFloat = 10
    /// The Activation area row's insets: the row inset at the sides, more room under the pictures.
    static let blockInsets = EdgeInsets(top: SettingsSpacing.s3, leading: SettingsMetrics.rowInset,
                                        bottom: 14, trailing: SettingsMetrics.rowInset)

    var body: some View {
        HStack(alignment: .top, spacing: SnapActivationScreen.choiceSpacing) {
            ForEach(SnapZonePreset.allCases) { preset in
                PictureChoice(preset.title, isSelected: selectedPreset == preset,
                              thumbnailHeight: SnapActivationScreen.pictureSize.height, action: { choose(preset) }) {
                    SnapActivationScreen(preset: preset, isSelected: selectedPreset == preset)
                }
                .frame(width: SnapActivationScreen.tileWidth)
            }
            PictureChoice("Custom", isSelected: selectedPreset == nil,
                          thumbnailHeight: SnapActivationScreen.pictureSize.height, action: { choose(nil) }) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 18))
                    .foregroundStyle(selectedPreset == nil ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(SettingsColor.text2))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .reportsSnapActivationPictureFrame()
                    .accessibilityHidden(true)
            }
            .frame(width: SnapActivationScreen.tileWidth)
        }
        .frame(width: SnapActivationScreen.rowWidth, alignment: .leading)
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

/// The Snap Zones diagram's measurements at one width. From 620 pt the eight zone cards sit around the
/// monitor; below that the monitor comes first and the cards follow in a grid.
struct SnapZoneLayout {
    static let sideColumnWidth: CGFloat = 132
    static let spacing: CGFloat = SettingsSpacing.s2
    static let cardHeight: CGFloat = 62
    static let maximumMonitorWidth: CGFloat = 480
    /// The legend line under the diagram and the space above it.
    static let legendHeight: CGFloat = 30
    /// The monitor stand under the screen and the space it needs.
    static let standHeight: CGFloat = 10
    /// Space between the two legend labels.
    static let legendSpacing: CGFloat = 22

    var width: CGFloat
    var isWide: Bool { width >= 620 }
    var columns: Int { width >= 300 ? 2 : 1 }
    var monitorWidth: CGFloat {
        let sides = 2 * (Self.sideColumnWidth + Self.spacing)
        return max(1, min(Self.maximumMonitorWidth, isWide ? width - sides : width))
    }
    var monitorHeight: CGFloat { monitorWidth / 1.6 }
    var height: CGFloat {
        let cards = isWide
            ? 2 * (Self.cardHeight + Self.spacing)
            : CGFloat(8 / columns) * (Self.cardHeight + Self.spacing)
        return monitorHeight + Self.standHeight + cards + Self.legendHeight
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
            let side = SnapZoneLayout.sideColumnWidth
            VStack(spacing: SnapZoneLayout.spacing) {
                if layout.isWide {
                    Grid(horizontalSpacing: SnapZoneLayout.spacing, verticalSpacing: SnapZoneLayout.spacing) {
                        GridRow {
                            zoneControl(.topLeft).frame(width: side)
                            zoneControl(.top).frame(width: layout.monitorWidth)
                            zoneControl(.topRight).frame(width: side)
                        }
                        GridRow {
                            zoneControl(.left).frame(width: side)
                            monitor(layout)
                            zoneControl(.right).frame(width: side)
                        }
                        GridRow {
                            zoneControl(.bottomLeft).frame(width: side)
                            zoneControl(.bottom).frame(width: layout.monitorWidth)
                            zoneControl(.bottomRight).frame(width: side)
                        }
                    }
                } else {
                    monitor(layout)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: SnapZoneLayout.spacing),
                                             count: layout.columns),
                              spacing: SnapZoneLayout.spacing) {
                        ForEach(SnapArea.allCases) { zoneControl($0) }
                    }
                }
                legend
            }
            .frame(maxWidth: .infinity)
        }
        .frame(height: SnapZoneLayout(width: availableWidth).height)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
    }

    /// "Drag here" in the accent colour, then "Window placement", centred under the diagram.
    private var legend: some View {
        HStack(spacing: SnapZoneLayout.legendSpacing) {
            Label("Drag here", systemImage: "arrow.up.left")
                .foregroundStyle(Color.accentColor)
            Label("Window placement", systemImage: "rectangle")
                .foregroundStyle(SettingsColor.text2)
        }
        .font(.system(size: 12))
        .frame(height: SnapZoneLayout.legendHeight - SnapZoneLayout.spacing)
    }

    private func select(_ area: SnapArea) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { selectedArea = area }
    }

    /// One zone card in the choice style: its action glyph, the zone name and the assigned action.
    private func zoneControl(_ area: SnapArea) -> some View {
        let assignedAction = assignment(for: area)
        let isMiddle = area == .top || area == .bottom
        return Button { select(area) } label: {
            HStack(spacing: 7) {
                if let assignedAction {
                    WindowActionGlyph(action: assignedAction)
                } else {
                    Image(systemName: "minus.rectangle")
                        .font(.system(size: 20))
                        .frame(width: 30, height: 26)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(area.shortTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SettingsColor.text1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                    Text(assignedAction?.title ?? "Disabled")
                        .font(SettingsFont.caption)
                        .foregroundStyle(SettingsColor.text2)
                        .lineLimit(2)
                }
            }
            .foregroundStyle(SettingsColor.text1)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, SettingsSpacing.s2)
            .frame(maxWidth: .infinity, minHeight: SnapZoneLayout.cardHeight, maxHeight: SnapZoneLayout.cardHeight,
                   alignment: isMiddle ? .center : .leading)
        }
        .buttonStyle(SettingsChoiceButtonStyle(isSelected: selectedArea == area))
        .accessibilityLabel(area.title)
        .accessibilityValue(assignedAction?.title ?? "Disabled")
        .accessibilityAddTraits(selectedArea == area ? .isSelected : [])
    }

    /// Today's plain monitor: a dark (or light) screen with an accent rim, the drag markers, the
    /// selected zone's window placement, and a stand under it.
    private func monitor(_ layout: SnapZoneLayout) -> some View {
        VStack(spacing: 0) {
            screen
                .frame(width: layout.monitorWidth, height: layout.monitorHeight)
            Capsule()
                .fill(SettingsColor.text3)
                .frame(width: layout.monitorWidth * 0.4, height: 3)
                .padding(.top, SnapZoneLayout.standHeight - 5)
                .padding(.bottom, 2)
                .accessibilityHidden(true)
        }
    }

    private var screen: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let content = CGRect(origin: .zero, size: size).insetBy(dx: 10, dy: 10)
            let outline = RoundedRectangle.settings(SettingsRadius.thumbnail)
            ZStack(alignment: .topLeading) {
                outline.fill(SettingsColor.well)

                if let action = assignment(for: selectedArea),
                   let placement = SnapZonePreviewGeometry.placement(for: action) {
                    let window = RoundedRectangle.settings(SettingsRadius.pane)
                    window
                        .fill(Color.accentColor.opacity(0.13))
                        .overlay(window.strokeBorder(SettingsColor.text3, lineWidth: 1))
                        .overlay { WindowActionGlyph(action: action).foregroundStyle(SettingsColor.text1) }
                        .frame(width: content.width * placement.width, height: content.height * placement.height)
                        .offset(x: content.minX + content.width * placement.x,
                                y: content.minY + content.height * placement.y)
                        .allowsHitTesting(false)
                }

                SnapActivationBands.diagram(width: size.width, edgeWidth: edgeWidth, cornerExtension: cornerExtension,
                                            selectedArea: SnapActivationBands.litArea(
                                                selectedArea: selectedArea, action: assignment(for: selectedArea)))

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
            .clipShape(outline)
            .overlay { outline.strokeBorder(Color.accentColor.opacity(0.4), lineWidth: 1.5) }
        }
    }

    private func assignment(for area: SnapArea) -> WindowAction? {
        bindings.first(where: { $0.area == area })?.action
    }
}

/// The drag markers on the Snap Zones monitor: square corners and thin edge bands, live-sized from the
/// Activation area. The selected zone is full accent while it has an action; the others are a soft accent tint.
struct SnapActivationBands: View {
    let edge: CGFloat
    let reach: CGFloat
    let selectedArea: SnapArea?

    @Environment(\.colorScheme) private var colorScheme

    /// The diagram's bands at display scale. An edge band is at least 4 points thick so that it stays visible.
    nonisolated static func diagram(
        width: CGFloat, edgeWidth: Double, cornerExtension: Double, selectedArea: SnapArea?
    ) -> Self {
        let scale = width / SnapZonePreviewGeometry.display.frame.size.width
        return Self(edge: max(4, edgeWidth * scale), reach: (edgeWidth + cornerExtension) * scale,
                    selectedArea: selectedArea)
    }

    /// The accent opacity of one marker. A marker that is not selected stays visible, so corner size still reads.
    nonisolated static func opacity(for area: SnapArea, selectedArea: SnapArea?, dark: Bool) -> Double {
        area == selectedArea ? 1 : (dark ? 0.28 : 0.2)
    }

    /// The zone whose marker is full accent: the selected zone, only while it has an action. A selected zone
    /// set to Disabled keeps the soft tint, because dragging there does nothing.
    nonisolated static func litArea(selectedArea: SnapArea?, action: WindowAction?) -> SnapArea? {
        action == nil ? nil : selectedArea
    }

    var body: some View {
        GeometryReader { proxy in
            ForEach(SnapArea.allCases) { area in
                let rect = band(for: area, in: proxy.size)
                let isCorner = ![SnapArea.top, .bottom, .left, .right].contains(area)
                RoundedRectangle.settings(isCorner ? SettingsRadius.pane : 0)
                    .fill(Color.accentColor.opacity(
                        Self.opacity(for: area, selectedArea: selectedArea, dark: colorScheme == .dark)))
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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
