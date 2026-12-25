// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import SwiftUI

/// A part of BetterTile that a user can turn off. Window tiling and the menu
/// bar panel are the base, so they are not here.
///
/// A feature has no setting of its own. `BetterTileModel.isOn` and
/// `setFeature` read and change the setting that the feature's own page shows.
enum AppFeature: CaseIterable, Identifiable {
    case dragSnapping, linkedResizing, layoutWheel, windowSwitcher, dockWindowPreviews, desktopBar, savedLayouts, focusEffects

    var id: Self { self }

    var title: String {
        switch self {
        case .dragSnapping: "Drag Snapping"
        case .linkedResizing: "Linked Resizing"
        case .layoutWheel: "Layout Wheel"
        case .windowSwitcher: "Window Switcher"
        case .dockWindowPreviews: "Dock Window Previews"
        case .desktopBar: "Desktop Bar"
        case .savedLayouts: "Saved Layouts"
        case .focusEffects: "Focus Effects"
        }
    }

    var caption: String {
        switch self {
        case .dragSnapping: "Drag a window to a screen edge to place it. Title-bar drags in Adaptive and Tabbed need it too."
        case .linkedResizing: "Resize two windows together at the edge they share, in Manual mode."
        case .layoutWheel: "Commands around the pointer while you hold a key or a mouse button."
        case .windowSwitcher: "Switch between single windows with Option-Tab or Command-Tab."
        case .dockWindowPreviews: "Point to an app in the Dock to see its windows."
        case .desktopBar: "Your desktops beside the Dock or at a screen edge."
        case .savedLayouts: "Put your apps back in the places you saved."
        case .focusEffects: "A halo, a border or dimming shows which window has focus."
        }
    }

    /// The page with the feature's other settings.
    var page: SettingsDestination {
        switch self {
        case .dragSnapping: .snapZones
        case .linkedResizing, .focusEffects: .windowLayout
        case .layoutWheel: .layoutWheel
        case .windowSwitcher: .windowSwitcher
        case .dockWindowPreviews: .windowPreviews
        case .desktopBar: .desktopBar
        case .savedLayouts: .savedLayouts
        }
    }

    /// The page's sidebar glyph. Two features share Window Layout, so they use the glyph of their command.
    @MainActor var glyph: SidebarGlyph {
        switch self {
        case .linkedResizing: .init(.symbol(AppCommand.toggle(.linkedResize).symbolName), color: SettingsColor.blue)
        case .focusEffects: .init(.symbol(AppCommand.toggle(.halo).symbolName), color: SettingsColor.orange)
        default: .init(destination: page)
        }
    }

    /// The feature that a page is about. Window Layout is about more than one.
    static func at(_ page: SettingsDestination) -> AppFeature? {
        page == .windowLayout ? nil : allCases.first { $0.page == page }
    }
}

extension BetterTileModel {
    func isOn(_ feature: AppFeature) -> Bool {
        switch feature {
        case .dragSnapping: configuration.snappingEnabled
        case .linkedResizing: configuration.linkedResizeEnabled
        case .layoutWheel: configuration.layoutWheel.isEnabled
        case .windowSwitcher: workspaceRuntime.map { $0.switching.shortcut != .off } == true
        case .dockWindowPreviews: workspaceRuntime?.switching.hoverApps == true
        case .desktopBar: workspaceRuntime?.switching.dock == true
        case .savedLayouts: savedLayoutsEnabled
        case .focusEffects: configuration.focusEffects.isEnabled
        }
    }

    /// Changes the feature's own setting. Returns the reason when nothing changed.
    @discardableResult func setFeature(_ feature: AppFeature, _ enabled: Bool) -> String? {
        guard enabled != isOn(feature) else { return nil }
        switch feature {
        case .dragSnapping: updateConfiguration { $0.snappingEnabled = enabled }
        case .linkedResizing: updateConfiguration { $0.linkedResizeEnabled = enabled }
        case .layoutWheel: updateConfiguration { $0.layoutWheel.isEnabled = enabled }
        case .focusEffects: updateConfiguration { $0.focusEffects.isEnabled = enabled }
        case .savedLayouts: setSavedLayoutsEnabled(enabled)
        case .windowSwitcher: workspaceRuntime?.setSwitcherEnabled(enabled)
        case .dockWindowPreviews: workspaceRuntime?.setDockHover(enabled)
        case .desktopBar: workspaceRuntime?.setDesktopBarEnabled(enabled)
        }
        // Taken here, so the reason does not show again on the feature's own page.
        let switchingProblem = workspaceRuntime?.takeBarProblem()
        guard isOn(feature) != enabled else { return nil }
        return switchingProblem ?? statusMessage ?? "Try again."
    }

    /// Why a feature that is on does not work now.
    func featureProblem(_ feature: AppFeature) -> String? {
        guard isOn(feature) else { return nil }
        switch feature {
        case .windowSwitcher: return workspaceRuntime?.shortcutPauseReason
        case .layoutWheel:
            let triggers = configuration.layoutWheel.triggers
            return layoutWheelMonitoringFailure
                ?? (!triggers.keyboardEnabled && triggers.mouse == .off ? "It has no trigger. Choose one in Layout Wheel." : nil)
        case .focusEffects:
            return configuration.activeFocusHalo == .off && !configuration.focusEffects.isSteady
                ? "No effect is chosen. Choose one in Window Layout." : nil
        default: return nil
        }
    }
}

/// The Features page: one switch for each part of BetterTile that a user can turn off.
struct FeaturesSettings: View {
    let model: BetterTileModel
    /// The answer to the last switch that the user changed.
    @State private var refusal: (feature: AppFeature, reason: String)?

    init(model: BetterTileModel, refusal: (feature: AppFeature, reason: String)? = nil) {
        self.model = model
        _refusal = State(initialValue: refusal)
    }

    static let footer = "Window tiling and the menu bar panel are always part of BetterTile, so they have no switch. "
        + "A feature that is off keeps its settings. Some of the memory it used comes back only after BetterTile restarts."

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsSpacing.s5) {
                if !model.hasAccessibilityPermission {
                    NoticeBanner(.problem, title: "Accessibility access needed",
                                 message: "These features cannot work with windows until macOS allows it.",
                                 action: .init(title: "Open Accessibility Settings", isPrimary: true) {
                        model.openAccessibilitySettings()
                    })
                    .settingsSearchRecedes()
                }
                SettingsGroup(searchTitle: "Features") {
                    ForEach(AppFeature.allCases) { feature in
                        SettingsRow(feature.title, glyph: feature.glyph, caption: feature.caption, valueCaption: reason(feature)) {
                            Toggle(feature.title, isOn: Binding(get: { model.isOn(feature) }, set: { set(feature, $0) }))
                                .labelsHidden().toggleStyle(.switch)
                        }
                        .disabled(!isAvailable(feature))
                    }
                } footer: {
                    GroupFooter(help: Self.footer)
                }
            }
            .padding(SettingsSpacing.s6)
        }
        .font(SettingsFont.body)
    }

    private func set(_ feature: AppFeature, _ enabled: Bool) {
        refusal = model.setFeature(feature, enabled).map { (feature, $0) }
    }

    private func reason(_ feature: AppFeature) -> String? {
        if let refusal, refusal.feature == feature { return refusal.reason }
        // The banner above says it once for every row.
        return model.hasAccessibilityPermission ? model.featureProblem(feature) : nil
    }

    private func isAvailable(_ feature: AppFeature) -> Bool {
        switch feature {
        case .windowSwitcher, .dockWindowPreviews, .desktopBar: model.workspaceRuntime != nil
        default: true
        }
    }
}

/// The one look of a page whose feature is off. The page stays usable under it.
struct FeatureOffBanner: View {
    let model: BetterTileModel
    let feature: AppFeature
    /// False on a page that shows a refused change itself.
    var showsRefusal = true
    let message: String
    @State private var refusal: String?

    var body: some View {
        if !model.isOn(feature) {
            NoticeBanner(.info, title: "\(feature.title) is off", message: refusal ?? message,
                         action: .init(title: "Turn On", isPrimary: true) {
                let reason = model.setFeature(feature, true)
                refusal = showsRefusal ? reason : nil
            })
            .settingsSearchRecedes()
            .settingsFrameProbe("feature-off")
        }
    }
}

/// The Saved Layouts page while the feature is off. It reads no layout and no app.
struct SavedLayoutsOffPage: View {
    let model: BetterTileModel
    @Environment(\.settingsSearch) private var search

    var body: some View {
        ScrollView {
            FeatureOffBanner(model: model, feature: .savedLayouts,
                             message: "Your layouts, their shortcuts and their display bindings stay saved.")
                .padding(SettingsSpacing.s6)
        }
        .font(SettingsFont.body)
        // A search result can ask for a sheet of the page. It must not open later, when the feature is on.
        .onChange(of: search?.sheet, initial: true) { _, sheet in if sheet != nil { search?.sheetOpened() } }
    }
}
