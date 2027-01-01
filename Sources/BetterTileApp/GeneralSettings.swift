// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

struct GeneralSettings: View {
    @Bindable var model: BetterTileModel
#if !DEBUG
    @Bindable var updatePresentation: UpdatePresentationModel
    @Binding var automaticallyChecksForUpdates: Bool
    let checkForUpdates: () -> Void
#endif
    let openSetup: () -> Void
    let openShortcuts: () -> Void
    let openSnapZones: () -> Void
    /// Opens Window Layout from the Default mode card.
    var openWindowLayout: () -> Void = {}
    var launchAtLogin: any LaunchAtLoginService = SystemLaunchAtLogin.shared
    var applyAppIcon: (AppIconStyle) -> Bool = { AppIconStyle.apply($0) }
    @State private var launchAtLoginState: LaunchAtLoginState = .off
    @State private var privacyExpanded = false
    @State private var finderIconUpdateFailed = false
    @AppStorage(ColorModePreference.defaultsKey) private var appearanceRawValue = ColorModePreference.system.rawValue
    @AppStorage(AppIconStyle.defaultsKey) private var appIconRawValue = AppIconStyle.defaultStyle.rawValue
    /// Follows the Dock-wait marker, so the caption changes when a launch retry releases it.
    @AppStorage(AppIconStyle.darkWaitsForDockKey) private var darkWaitsForDock: String?
    @State private var shownLegalDocument: LegalDocument?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsSpacing.s5) {
                if !model.hasAccessibilityPermission || model.hasScopedAccess {
                    accessibilityNotice.settingsSearchRecedes()
                }
                statusCards
                startup
                appearance
                keyboard
                updates
                compatibility
                privacy
                about
                StatusMessage(model: model)
            }
            .padding(SettingsSpacing.s6)
        }
        .font(SettingsFont.body)
        .controlSize(.regular)
        .previewPermissionStatus(model.windowPreviews)
        .sheet(item: $shownLegalDocument) { LegalDocumentView(document: $0) }
        .onAppear {
            refreshLaunchAtLogin()
        }
        .settingsSearchOpens($privacyExpanded) { reveals, _ in reveals.contains(.privacyDetails) ? true : nil }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Both settings can change while BetterTile is in the background.
            refreshLaunchAtLogin()
            model.refreshPermission()
        }
    }

    // MARK: - Status

    @ViewBuilder
    private var accessibilityNotice: some View {
        if model.hasScopedAccess {
            NoticeBanner(
                .info, title: "Check access for each app",
                message: BetterTileModel.scopedAccessMessage,
                action: .init(title: "Review Access…", perform: model.openAccessibilitySettings),
                secondaryAction: .init(title: "Check Again", perform: model.recheckAccessibilityPermission)
            )
        } else if model.configuration.accessibilityPromptRequested || model.isWaitingForAccessibilityPermission {
            NoticeBanner(
                .problem, title: "Enable Accessibility in System Settings",
                message: model.accessibilityCheckMessage ?? SetupAssistantView.accessInstructions(
                    for: ProcessInfo.processInfo.operatingSystemVersion
                ),
                action: .init(title: "Open Accessibility Settings", isPrimary: true, perform: model.openAccessibilitySettings),
                secondaryAction: .init(title: "Check Again", perform: model.recheckAccessibilityPermission)
            )
        } else {
            NoticeBanner(
                .problem, title: "Accessibility access needed",
                message: "Allow BetterTile to inspect, move and resize windows.",
                action: .init(title: "Request Access…", isPrimary: true, perform: model.requestAccessibilityPermission)
            )
        }
    }

    /// Keep the two permissions together. A narrow page puts them on the first
    /// row and gives the other cards equal space below.
    private var statusCards: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: SettingsSpacing.s3) {
                permissionCards
                featureCards
            }
            VStack(spacing: SettingsSpacing.s3) {
                HStack(alignment: .top, spacing: SettingsSpacing.s3) { permissionCards }
                HStack(alignment: .top, spacing: SettingsSpacing.s3) { featureCards }
            }
        }
    }

    @ViewBuilder private var permissionCards: some View {
        statusCard(0) { accessibilityCard.settingsSearchStatusCard("Accessibility") }
        statusCard(4) {
            StatusCardLink(opens: "Window Previews", action: {
                model.requestedSettingsDestination = .windowPreviews
            }) {
                let access = model.windowPreviews
                StatusCard("Screen Recording", systemImage: "record.circle",
                           value: access.status, caption: access.detail(motion: model.effectiveWindowMotion),
                           tint: access.systemGrant == true ? SettingsColor.green : SettingsColor.pink)
            }
            .settingsSearchStatusCard("Screen Recording")
        }
    }

    @ViewBuilder private var featureCards: some View {
        // These three repeat settings that the search finds in their own place.
        statusCard(1) { defaultModeCard.settingsSearchRecedes() }
        statusCard(2) { updatesCard.settingsSearchRecedes() }
        statusCard(3) { shortcutsCard.settingsSearchRecedes() }
    }

    /// Leave room for the full Screen Recording heading in a single row.
    /// After wrapping, the shorter cards can shrink beside a persistent scroll bar.
    static let statusCardIdealWidth: CGFloat = 180

    private func statusCard(_ index: Int, @ViewBuilder card: () -> some View) -> some View {
        card()
            .frame(minWidth: 0, idealWidth: Self.statusCardIdealWidth, maxWidth: .infinity)
            .settingsFrameProbe("status card \(index)")
    }

    private var defaultModeCard: some View {
        StatusCardLink(opens: "Window Layout", action: openWindowLayout) {
            StatusCard("Default mode", glyph: .mode(model.configuration.defaultLayoutMode), value: defaultModeTitle,
                       caption: "New desktops start here.", tint: .accentColor)
        }
    }

    private var shortcutsCard: some View {
        StatusCardLink(opens: "Shortcuts", action: openShortcuts) {
            StatusCard("Shortcuts", systemImage: "keyboard",
                       value: model.configuration.keyboardShortcutsEnabled ? "On" : "Off",
                       caption: "\(assignedShortcutCount) shortcuts set.", tint: SettingsColor.purple)
        }
    }

    @ViewBuilder
    private var accessibilityCard: some View {
        if model.hasScopedAccess {
            StatusCard("Accessibility", systemImage: "checkmark.shield",
                       value: "Selected apps", caption: "Access can vary by app.", tint: SettingsColor.orange)
        } else if model.hasAccessibilityPermission {
            StatusCard("Accessibility", systemImage: "checkmark.circle.fill", value: "Granted",
                       caption: model.accessibilityScope == .unknown ? "Access can vary by app." : "Windows can move and resize.",
                       tint: SettingsColor.green)
        } else if model.isWaitingForAccessibilityPermission {
            StatusCard("Accessibility", systemImage: "hourglass", value: "Checking…",
                       caption: "Waiting for System Settings.", tint: SettingsColor.orange)
        } else {
            StatusCard("Accessibility", systemImage: "exclamationmark.triangle.fill", value: "Required",
                       caption: "Windows cannot move yet.", tint: SettingsColor.red, valueTint: SettingsColor.red)
        }
    }

    @ViewBuilder
    private var updatesCard: some View {
#if DEBUG
        StatusCard("Updates", systemImage: "arrow.clockwise", value: "Unavailable",
                   caption: "Development build.", tint: SettingsColor.gray)
#else
        if let update = updatePresentation.state.availableUpdate {
            StatusCard("Updates", systemImage: "arrow.down.circle.fill", value: "\(update.displayVersion) available",
                       caption: "See Updates below.", tint: SettingsColor.orange, valueTint: SettingsColor.orange)
        } else {
            StatusCard("Updates", systemImage: "arrow.clockwise",
                       value: automaticallyChecksForUpdates ? "Automatic" : "Manual",
                       caption: automaticallyChecksForUpdates ? "Checks run automatically." : "Automatic checks are off.",
                       tint: SettingsColor.gray)
        }
#endif
    }

    // MARK: - Groups

    /// The App icon row's caption from the stored choice and the Dock-wait marker.
    private var appIconRowCaption: String {
        Self.appIconCaption(
            showDockIcon: model.configuration.showDockIcon,
            selection: AppIconStyle(rawValue: appIconRawValue) ?? .defaultStyle,
            darkWaitsForDock: darkWaitsForDock != nil
        )
    }

    static let appIconCaptionProbePrefix = "app icon caption: "

    private var startup: some View {
        SettingsGroup("Startup") {
            SettingsRow("Launch at login", caption: launchAtLoginCaption) {
                HStack(spacing: SettingsSpacing.s2) {
                    if launchAtLoginState == .needsApproval {
                        Button("Open Login Items…") { launchAtLogin.openLoginItemsSettings() }
                    }
                    Toggle("Launch at login", isOn: launchAtLoginBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .disabled(launchAtLoginState == .unavailable)
                }
            }
            SettingsRow("Show Dock icon", caption: "Also lists BetterTile in Cmd-Tab.") {
                Toggle("Show Dock icon", isOn: configurationBinding(\.showDockIcon))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            SettingsRow("App icon", caption: appIconRowCaption) {
                AppIconPicker(
                    selectedRawValue: $appIconRawValue,
                    finderIconUpdateFailed: $finderIconUpdateFailed,
                    applyAppIcon: applyAppIcon
                )
            }
            // A test reads the caption that the row shows, with the stored choice and marker.
            .settingsFrameProbe(Self.appIconCaptionProbePrefix + appIconRowCaption)
            SettingsRow(
                "Show overlays in screen recordings",
                caption: "Includes the Layout Wheel, previews, drop cues and focus effects in recordings. "
                    + "Tab bars, dividers, setup progress and allowed result pills always show."
            ) {
                Toggle("Show overlays in screen recordings", isOn: configurationBinding(\.showsOverlaysInScreenRecordings))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            ResultPillsRow(selection: configurationBinding(\.resultPills))
        } footer: {
            GroupFooter(
                help: "Reset to Default leaves Launch at login as it is; macOS keeps that setting.",
                isAtDefault: startupIsAtDefault
            ) {
                finderIconUpdateFailed = !Self.resetStartup(
                    model: model, iconRawValue: $appIconRawValue, applyAppIcon: applyAppIcon
                )
            }
        }
    }

    private var appearance: some View {
        SettingsGroup("Appearance") {
            SettingsRow("BetterTile appearance", caption: "System follows the macOS appearance.") {
                Picker("BetterTile appearance", selection: appearanceBinding) {
                    ForEach(ColorModePreference.allCases) { appearance in
                        Text(appearance.title).tag(appearance)
                    }
                }
                .settingsSegmented()
            }
        }
    }

    private var keyboard: some View {
        SettingsGroup("Keyboard") {
            SettingsRow("Setup Assistant", caption: "Review permissions and window controls.") {
                Button("Open Setup Assistant…", action: openSetup)
            }
        } footer: {
            HStack(spacing: 0) {
                Text("Change shortcuts in ")
                Button("Shortcuts", action: openShortcuts).buttonStyle(.link)
                Text(". Drag snapping is in ")
                Button("Snap Zones", action: openSnapZones).buttonStyle(.link)
                Text(".")
            }
            .font(SettingsFont.caption)
            .foregroundStyle(SettingsColor.text2)
            .padding(.horizontal, SettingsMetrics.rowInset)
        }
    }

    private var updates: some View {
        SettingsGroup("Updates") {
#if DEBUG
            // One subview, so the label and the first row share a cell without a hairline between them.
            VStack(alignment: .leading, spacing: 0) {
                SettingsOverline("Debug builds only")
                    .padding(.horizontal, SettingsMetrics.rowInset)
                    .padding(.top, SettingsSpacing.s3)
                SettingsRow("BetterTile updates", caption: "Version \(installedVersion). Updates are unavailable in development builds.") {
                    EmptyView()
                }
            }
            SettingsRow("Development details", caption: "Use an Apple Development Personal Team for permission persistence across rebuilds.") {
                Image(systemName: "hammer").foregroundStyle(SettingsColor.text2)
            }
#else
            SettingsRow("Automatically check for updates") {
                Toggle("Automatically check for updates", isOn: $automaticallyChecksForUpdates)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            if let update = updatePresentation.state.availableUpdate {
                SettingsRow("BetterTile updates", caption: "Version \(update.displayVersion) is available. You have \(installedVersion).") {
                    HStack(spacing: SettingsSpacing.s2) {
                        UpdateVersionBadge(version: update.displayVersion)
                        Button("View Update…", action: checkForUpdates)
                            .accessibilityLabel("View update, version \(update.displayVersion)")
                    }
                }
            } else {
                SettingsRow("BetterTile updates", caption: "Version \(installedVersion) is installed.") {
                    Button("Check for Updates…", action: checkForUpdates)
                }
            }
#endif
        }
    }

    private var compatibility: some View {
        SettingsGroup("Compatibility") {
            SettingsRow("Enhanced accessibility", caption: "How BetterTile treats apps that expose extra window detail.") {
                Picker("Enhanced accessibility", selection: configurationBinding(\.enhancedUserInterfacePolicy)) {
                    ForEach(EnhancedUserInterfacePolicy.allCases, id: \.self) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        } footer: {
            GroupFooter(
                help: "Some apps reinterpret window positions while enhanced accessibility is on, so BetterTile turns it "
                    + "off while it moves a window. " + model.configuration.enhancedUserInterfacePolicy.explanation,
                isAtDefault: model.configuration.enhancedUserInterfacePolicy == .disableAndRestore
            ) {
                model.updateConfiguration { $0.enhancedUserInterfacePolicy = .disableAndRestore }
            }
        }
    }

    private var privacy: some View {
        SettingsGroup("Privacy") {
            SettingsRow("Window Previews", caption: model.windowPreviews.enabled
                        ? "On. Pictures stay in memory only while you switch or browse."
                        : "Optional. App icons and window titles work without Screen Recording.") {
                Button("Window Previews") { model.requestedSettingsDestination = .windowPreviews }
            }
            DisclosureGroup(isExpanded: $privacyExpanded) {
                Text(
                    "BetterTile uses public Accessibility APIs. It observes global left-button "
                        + "ordering for snapping and linked resizing. Layout Wheel observes its "
                        + "configured modifiers and limited gesture input. Its optional Middle "
                        + "Click trigger reserves the chosen plain or Option–middle click system-wide while "
                        + "enabled. Window Previews and Glide share Screen Recording access. You can turn "
                        + "off previews and choose Instant motion independently. BetterTile does not request "
                        + "Input Monitoring."
                )
                .font(SettingsFont.caption)
                .foregroundStyle(SettingsColor.text2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, SettingsSpacing.s1)
            } label: {
                SettingsSearchTitle("What BetterTile can see")
                    .foregroundStyle(SettingsColor.text1)
            }
            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
            .padding(.horizontal, SettingsMetrics.rowInset)
            .frame(minHeight: SettingsMetrics.rowMinHeight)
            .settingsSearchRow("What BetterTile can see")
        }
    }

    private var about: some View {
        SettingsGroup("About") {
            SettingsRow("Version") {
                Text(installedVersion)
                    .foregroundStyle(SettingsColor.text2)
                    .monospacedDigit()
                    .textSelection(.enabled)
            }
            ForEach(LegalDocument.allCases) { document in
                SettingsRow(document.title, caption: caption(for: document)) {
                    Button("\(document.title)…") { shownLegalDocument = document }
                        .disabled(document.contents == nil)
                }
            }
        }
    }

    // MARK: - Helpers

    private func caption(for document: LegalDocument) -> String {
        switch document {
        case .license:
            "Copyright (C) 2026 LMC-Karma. GPL-3.0 or later, with no warranty. Free, with no ads and no tracking."
        case .notices:
            "Sparkle and its licenses."
        }
    }

    private var launchAtLoginCaption: String? {
        switch launchAtLoginState {
        case .on, .off: nil
        case .needsApproval: "Allow BetterTile in System Settings › General › Login Items."
        case .unavailable: "Available when BetterTile runs from the Applications folder."
        }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLoginState == .on || launchAtLoginState == .needsApproval },
            set: { enabled in
                do {
                    try launchAtLogin.setEnabled(enabled)
                } catch {
                    model.statusMessage = "Launch at login could not change: \(error.localizedDescription)"
                }
                refreshLaunchAtLogin()
            }
        )
    }

    private func refreshLaunchAtLogin() {
        launchAtLoginState = launchAtLogin.state
    }

    private var startupIsAtDefault: Bool {
        Self.startupIsAtDefault(configuration: model.configuration, iconRawValue: appIconRawValue)
    }

    static func startupIsAtDefault(configuration: BetterTileConfiguration, iconRawValue: String) -> Bool {
        !configuration.showDockIcon
            && !configuration.showsOverlaysInScreenRecordings
            && configuration.resultPills == .defaultValue
            && (AppIconStyle(rawValue: iconRawValue) ?? .defaultStyle) == .defaultStyle
    }

    static func resetStartup(
        model: BetterTileModel, iconRawValue: Binding<String>, defaults: UserDefaults = .standard,
        applyAppIcon: (AppIconStyle) -> Bool
    ) -> Bool {
        model.updateConfiguration {
            $0.showDockIcon = false
            $0.showsOverlaysInScreenRecordings = false
            $0.resultPills = .defaultValue
        }
        // Without a saved choice the default icon already shows. Saving one would let this reset, or the
        // next launch, replace a Finder icon the user set outside BetterTile.
        guard defaults.string(forKey: AppIconStyle.defaultsKey) != nil else { return true }
        iconRawValue.wrappedValue = AppIconStyle.defaultStyle.rawValue
        return applyAppIcon(.defaultStyle)
    }

    private var assignedShortcutCount: Int {
        model.configuration.shortcuts.filter { $0.shortcut != nil }.count
    }

    private var defaultModeTitle: String {
        switch model.configuration.defaultLayoutMode.availableMode {
        case .manual, .linked: "Manual"
        case .bento: "Adaptive"
        case .tabbed: "Tabbed"
        }
    }

    private var appearanceBinding: Binding<ColorModePreference> {
        Binding(
            get: { ColorModePreference(rawValue: appearanceRawValue) ?? .system },
            set: { appearance in
                appearanceRawValue = appearance.rawValue
                ColorModePreference.apply(appearance)
            }
        )
    }

    private func configurationBinding<Value>(
        _ keyPath: WritableKeyPath<BetterTileConfiguration, Value>
    ) -> Binding<Value> {
        Binding(
            get: { model.configuration[keyPath: keyPath] },
            set: { value in
                model.updateConfiguration { $0[keyPath: keyPath] = value }
            }
        )
    }

    private var installedVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        guard let build, !build.isEmpty, build != version else { return version }
        return "\(version) (\(build))"
    }
}

extension GeneralSettings {
    /// The App icon row's caption. An older pin can keep a stale image after an upgrade. Removing
    /// and re-pinning BetterTile lets the Dock use the plug-in. After a Dock restart, the tile can
    /// keep its last image until BetterTile launches again. Keep in Dock appears only on the
    /// running Dock icon, so a re-pin needs Show Dock icon on. With Dark selected, the caption also
    /// says that Dark follows the macOS icon style. While the saved Dark choice waits for a
    /// different Dock session (`darkWaitsForDock`), it also says when the pinned icon follows. The
    /// rare custom Finder icon case, where the pinned icon stays flat Dark, is in the
    /// documentation, not here.
    static func appIconCaption(showDockIcon: Bool, selection: AppIconStyle, darkWaitsForDock: Bool = false) -> String {
        let changes = showDockIcon
            ? "Changes BetterTile’s icon in Finder and in the Dock. "
            : "Changes BetterTile’s icon in Finder and on a pinned Dock icon. "
        var follows = selection == .dark
            ? "Dark follows the macOS Icon & widget style, including Clear and Tinted. "
            : ""
        if selection == .dark, darkWaitsForDock {
            follows += "A pinned Dock icon follows after the Dock restarts, for example at the next login, "
                + "once BetterTile opens. "
        }
        let repin = showDockIcon
            ? "If a pinned Dock icon keeps an old image, quit BetterTile and remove it from the Dock, "
                + "then open BetterTile and choose Options › Keep in Dock."
            : "If a pinned Dock icon keeps an old image, turn on Show Dock icon above to pin BetterTile again."
        return changes + follows + repin
    }
}

/// The segmented control needs most of a narrow page. Give the explanation
/// the width of the row so it stays legible at the smallest Settings size.
struct ResultPillsRow: View {
    @Binding var selection: ResultPillVisibility

    private var help: String {
        let choice = switch selection {
        case .always: "Show all results, including successful actions."
        case .problemsOnly: "Show only warnings and failures."
        case .never: "Hide all result pills, including warnings and failures."
        }
        return choice + " Save and Restore always show progress. Undo stays in Saved Layouts."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow("Result pills") {
                Picker("Result pills", selection: $selection) {
                    ForEach(ResultPillVisibility.allCases, id: \.self) { value in
                        Text(value.title).tag(value)
                    }
                }
                .settingsSegmented()
            }
            .accessibilityHint(help)
            HelpText(help)
                .padding(.bottom, SettingsMetrics.rowVerticalPadding)
        }
    }
}

/// A status card that opens the page it summarises. The card keeps its look; a click, an Accessibility
/// Press, or Space with keyboard navigation opens the page.
struct StatusCardLink<Card: View>: View {
    let opens: String
    let action: () -> Void
    @ViewBuilder let card: () -> Card

    var body: some View {
        Button(action: action) { card() }
            .buttonStyle(StatusCardButtonStyle())
            .help("Open \(opens)")
            .accessibilityHint(Text("Opens \(opens)."))
    }
}

/// A status card under the pointer takes the choice hover fill; while pressed, the stronger fill. Both are
/// drawn between the card's surface and its text.
private struct StatusCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CardBody(label: configuration.label, isPressed: configuration.isPressed)
    }

    private struct CardBody: View {
        let label: Configuration.Label
        let isPressed: Bool
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle.settings(SettingsRadius.group)
            // The fill sits under the card's text, so the text keeps full contrast.
            label
                .environment(\.statusCardHighlight, isPressed ? SettingsColor.fillStrong
                    : isHovered ? SettingsColor.neutralChoiceHover : nil)
                .contentShape(shape)
                .onHover { isHovered = $0 }
        }
    }
}

/// The three app icon choices, shown as picture choices in the App icon row.
struct AppIconPicker: View {
    @Binding var selectedRawValue: String
    @Binding var finderIconUpdateFailed: Bool
    var applyAppIcon: (AppIconStyle) -> Bool = { AppIconStyle.apply($0) }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
            HStack(alignment: .top, spacing: SettingsSpacing.s2) {
                ForEach(AppIconStyle.allCases) { style in
                    PictureChoice(style.title, isSelected: selected == style, action: { select(style) }) {
                        Group {
                            if let image = style.image {
                                Image(nsImage: image)
                                    .resizable()
                                    .interpolation(.high)
                                    .scaledToFit()
                            } else {
                                Image(systemName: "app")
                                    .font(.title)
                            }
                        }
                        .padding(SettingsSpacing.s1)
                    }
                    .frame(width: 84)
                    .help("Select the \(style.title) app icon")
                }
            }
            if finderIconUpdateFailed {
                Text("Finder’s icon couldn’t be updated. Make sure BetterTile is in a writable folder, then select the icon again.")
                    .font(SettingsFont.caption)
                    .foregroundStyle(SettingsColor.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var selected: AppIconStyle {
        AppIconStyle(rawValue: selectedRawValue) ?? .defaultStyle
    }

    func select(_ style: AppIconStyle) {
        selectedRawValue = style.rawValue
        finderIconUpdateFailed = !applyAppIcon(style)
    }
}
