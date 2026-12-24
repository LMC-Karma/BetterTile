// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// Every page of the Settings window. The case order is the order the search uses when it has to
/// pick a new page; the sidebar groups the pages differently (see `SettingsView`).
enum SettingsDestination: String, CaseIterable, Identifiable {
    case general = "General"
    case windowLayout = "Window Layout"
    case shortcuts = "Shortcuts"
    case snapZones = "Snap Zones"
    case menuBar = "Menu Bar"
    case layoutWheel = "Layout Wheel"
    case applicationRules = "Per-App Rules"
    case savedLayouts = "Saved Layouts"
    case workspaces = "Workspaces"
    case windowSwitcher = "Window Switcher"
    case windowPreviews = "Window Previews"
    case desktopBar = "Desktop Bar"

    var id: Self { self }

    /// The Window Management sidebar section, top to bottom.
    static let windowManagementDestinations: [Self] = [
        .windowLayout, .workspaces, .savedLayouts, .shortcuts, .snapZones, .menuBar, .layoutWheel,
    ]

    static let switchingDestinations: [Self] = [.windowPreviews, .windowSwitcher, .desktopBar]

    var icon: SidebarGlyph.Icon {
        switch self {
        case .general: .symbol("gearshape")
        case .windowLayout: .layoutGlyph(.layouts)
        case .shortcuts: .symbol("keyboard")
        case .snapZones: .symbol("square.grid.3x3.fill")
        case .menuBar: .symbol("menubar.rectangle")
        case .layoutWheel: .wheel
        case .applicationRules: .symbol("app.badge.checkmark")
        case .savedLayouts: .symbol("rectangle.stack")
        case .workspaces: .symbol("rectangle.3.group")
        case .windowSwitcher: .symbol("macwindow.on.rectangle")
        case .windowPreviews: .symbol("photo.on.rectangle")
        case .desktopBar: .symbol("dock.rectangle")
        }
    }

    var tileColor: Color {
        switch self {
        case .general, .shortcuts: SettingsColor.gray
        case .windowLayout: SettingsColor.blue
        case .snapZones: SettingsColor.teal
        case .menuBar: SettingsColor.orange
        case .layoutWheel: SettingsColor.purple
        case .applicationRules: SettingsColor.green
        case .savedLayouts: SettingsColor.indigo
        case .workspaces: SettingsColor.purple
        case .windowSwitcher: SettingsColor.blue
        case .windowPreviews: SettingsColor.pink
        case .desktopBar: SettingsColor.teal
        }
    }

    var subtitle: String {
        switch self {
        case .general: "Check that BetterTile is ready, then adjust how it starts and looks."
        case .windowLayout: "Choose how windows are arranged on each desktop."
        case .shortcuts: "Set keyboard shortcuts for window actions."
        case .snapZones: "Drag a window to a screen edge or corner to place it."
        case .menuBar: "Choose the menu bar icons and the window actions in your menu."
        case .layoutWheel: "A radial menu for placing the focused window."
        case .applicationRules: "Choose apps BetterTile leaves alone, in whole or in part."
        case .savedLayouts: "Bring your apps back into place."
        case .workspaces: "Save and restore your desktops, apps and window positions."
        case .windowSwitcher: "Switch between individual windows, even in the same app."
        case .windowPreviews: "Choose window pictures and what appears when you point to a Dock app."
        case .desktopBar: "Switch desktops beside the Dock or at a screen edge."
        }
    }

    /// True when the phrase is blank, or when its trimmed, lower-cased form occurs anywhere in the
    /// page title or in the page's search terms. Inner whitespace is compared as typed.
    func matchesSearch(_ phrase: String) -> Bool {
        matches(normalized: Self.normalized(phrase))
    }

    /// Keep catalogue order for automatic selection, even when the sidebar orders pages differently.
    static func matchingPages(for phrase: String) -> [Self] {
        guard !phrase.isEmpty else { return allCases }
        let needle = normalized(phrase)
        return needle.isEmpty ? allCases : allCases.filter { $0.matches(normalized: needle) }
    }

    private static func normalized(_ phrase: String) -> String {
        phrase.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func matches(normalized needle: String) -> Bool {
        needle.isEmpty || rawValue.lowercased().contains(needle) || searchCorpus.contains(needle)
    }

    /// Lower-case words a person might type to find this page, as one space-separated string.
    private var searchCorpus: String {
        switch self {
        case .general:
            "permission accessibility screen recording dock icon classic ice blue appearance light dark system drag snapping application update automatic check macos tiling move resize edge advanced enhanced user interface chromium electron voiceover request access open accessibility settings check again open setup assistant bettertile drag snapping automatically check for updates version view update check for updates update available show dock icon app icon license third-party notices legal restore after moving leave disabled enhanced accessibility start & personalize enable window controls keep bettertile ready about bettertile bettertile at a glance default mode adaptive compatibility development details macos window tiling launch at login startup login items privacy what bettertile can see bettertile appearance bettertile updates keyboard show overlays in screen recordings screenshots snap previews drop cues capture screen capture layout previews result pills result pill notification message toast overlay layout applied only problems icon & widget style clear tinted"
        case .windowLayout:
            "default mode manual native bento adaptive tabbed tabs pane preset linked divider ghost resize preview appearance liquid glass transparency opaque transparent new window side automatic dock space hide auto-hide compact always visible tab bar presentation pane gap balance thin standard wide balanced starting layout single pane columns rows main grid show settings for window mode when a desktop has one window balance on new window apply starting layout restore pane size when switching tabs leave space for dock resize adjacent windows together window feedback window motion glide spring animation screen recording divider width use liquid glass swap delay instant short long keep desktop modes when displays change dock undock screen place windows all in one pane one per pane keep adaptive panes " + Self.tabbedPresetTerms
        case .shortcuts:
            "shortcut shortcuts keyboard hotkey hotkeys keybinding keybindings keys binding record recording duplicate conflict modified reset reset all shortcuts search actions command control option shift halves thirds quarters sixths position size move resize displays restore tabs left half right half top half bottom half left third center third right third left two thirds right two thirds top left quarter top right quarter bottom left quarter bottom right quarter top left sixth top center sixth top right sixth bottom left sixth bottom center sixth bottom right sixth maximize almost maximize center center resize move left move right move up move down grow width shrink width grow height shrink height previous display next display restore show tab bar next tab previous tab move tab left move tab right move tab to next pane move tab to previous pane halves thirds quarters sixths position & size move resize displays & restore tabs enable disable master toggle bettertile keyboard shortcuts"
        case .snapZones:
            "drag snap edge corner activation area width size reach extension title bar double click maximize bettertile drag snapping macos window tiling move resize native compatibility saved zones narrow standard wide custom window top double-click the top of a window to maximize or restore"
        case .menuBar:
            "menu bar actions order visibility reorder drag restore defaults menu bar icons icon style classic filled outline small framed show menu bar icon status item show repair layout icon repair layout update blue dot update mark arrow icon badge"
        case .layoutWheel:
            "wheel layout radial pie ring sector hub gesture middle click mouse button control option shift command modifier trigger shortcut hold activation one level two levels repair layout repair bento empty cancel tab next tab previous tab move tab pane keyboard modifiers style rings sectors wheel size custom grouped reset sector assignments appearance liquid glass strength light dark quick flick child children all fans one fan ice ember mist clear fade zoom bounce ripple frosted smoked smoke calm fan child open the wheel modifier keys hold delay mouse trigger option + middle click option middle click right control edit wheel visible fans all fans one fan click an icon to assign swap inner and outer rings reset layout wheel reset slot group contents add child remove child content levels wheel appearance size small medium large fine-tuning fine tuning look motion feel sub-menus sub menus submenus highlight color names action tint translucency opaque transparent opening closing pointer lean arrangement keep sub-menu open play opening play closing reset to style defaults reset appearance"
        case .applicationRules:
            "app application rule exclude ignore bento adaptive manage per-app exception skip leave alone enabled participation matching live windows"
        case .savedLayouts:
            "saved layout canvas desktop display app slot geometry pane group tab import export json file reload rename delete use as default"
        case .workspaces:
            "desktop workspaces save current setup restore setup restore on launch ask to restore restore last restore automatically without asking automatic restore offer to restore forget setup workspace continuity spaces mission control workspace name name this desktop default layout remember arrangement keep arrangement updated keep workspaces on this mac at sign-in sign in reconnect remind me do nothing login desktop number manual adaptive tabbed default window mode restore workspace reopen apps window positions"
        case .windowSwitcher:
            "switching & dock switch windows command-tab option-tab command tab option tab ⌘tab ⌥tab alt tab shortcut keyboard grid list view switcher size small medium large type to search include windows on other desktops hover close minimize show on pointer display active window’s display active window main display preview size"
        case .windowPreviews:
            "switching & dock pictures from other desktops thumbnails screen recording access enable window previews icons only dock hover side by side horizontal stacked vertical picture size small medium large labels regular compact preview size windows and pictures show windows on hover remote pictures"
        case .desktopBar:
            "switching & dock show desktop bar placement beside dock left edge right edge display pointer stay visible overflow pages scroll dock companion dock widget show chevron collapse expand fold hide bar auto-hide match dock size bar size small medium large desktop style miniatures thumbnails numbers buttons appearance clear regular solid liquid glass dock hover try desktop bar preview size"
        }
    }

    /// True when the page's content scrolls up to the shell's page header. Saved Layouts draws its
    /// own header and fade; Per-App Rules starts with a fixed list that must not fade.
    var scrollsUnderTheShellHeader: Bool {
        switch self {
        case .savedLayouts, .applicationRules: false
        default: true
        }
    }

    /// Window Layout is also found by the title of every Tabbed preset.
    private static let tabbedPresetTerms = TabbedPreset.allCases.map { $0.title.lowercased() }.joined(separator: " ")
}

/// The pages a person moved through in the Settings window, for the back and forward buttons.
///
/// Every page change is a visit, except a move made by `back` or `forward`. A visit clears the
/// forward pages, as in a browser. The back list keeps the most recent `limit` pages.
struct SettingsPageHistory: Equatable {
    static let limit = 50

    private(set) var backPages: [SettingsDestination] = []
    private(set) var forwardPages: [SettingsDestination] = []

    var canGoBack: Bool { !backPages.isEmpty }
    var canGoForward: Bool { !forwardPages.isEmpty }

    /// Records a move from `current` to `next`. A move to the same page changes nothing.
    mutating func visit(from current: SettingsDestination, to next: SettingsDestination) {
        guard current != next else { return }
        backPages.append(current)
        if backPages.count > Self.limit { backPages.removeFirst(backPages.count - Self.limit) }
        forwardPages.removeAll()
    }

    /// The previous page, or nil when there is none. `current` becomes the first forward page.
    mutating func back(from current: SettingsDestination) -> SettingsDestination? {
        guard let previous = backPages.popLast() else { return nil }
        forwardPages.append(current)
        return previous
    }

    /// The next page, or nil when there is none. `current` becomes the last back page.
    mutating func forward(from current: SettingsDestination) -> SettingsDestination? {
        guard let next = forwardPages.popLast() else { return nil }
        backPages.append(current)
        return next
    }
}

/// The shown Settings page and its history. Setting `page` records a visit; `goBack` and
/// `goForward` move through the history without recording one.
///
/// History holds only pages the person chose. A page the search picks is shown but never enters
/// the history: Back, Forward, and the next visit all start from `chosenPage`, the last page the
/// person chose, as if the search had not moved.
@MainActor @Observable final class SettingsNavigator {
    var page: SettingsDestination {
        didSet {
            if isMovingThroughHistory { return }
            history.visit(from: chosenPage, to: page)
            chosenPage = page
        }
    }

    private(set) var history = SettingsPageHistory()
    /// The last page the person chose. It differs from `page` while a search-picked page shows.
    private(set) var chosenPage: SettingsDestination
    @ObservationIgnored private var isMovingThroughHistory = false

    init(page: SettingsDestination) {
        self.page = page
        chosenPage = page
    }

    /// Shows `destination` without recording a visit, for moves the person did not choose, such
    /// as the search picking the first matching page.
    func replacePage(with destination: SettingsDestination) {
        move(to: destination)
    }

    func goBack() {
        guard let previous = history.back(from: chosenPage) else { return }
        chosenPage = previous
        move(to: previous)
    }

    func goForward() {
        guard let next = history.forward(from: chosenPage) else { return }
        chosenPage = next
        move(to: next)
    }

    private func move(to destination: SettingsDestination) {
        isMovingThroughHistory = true
        page = destination
        isMovingThroughHistory = false
    }
}

/// The version line at the bottom of the sidebar: "v0.7.2", with "Version 0.7.2 (24)" as its tooltip.
struct SettingsVersionFooter: View {
    struct Label: Equatable {
        let text: String
        let tooltip: String
    }

    let label: Label?

    init(bundle: Bundle = .main) {
        label = Self.label(
            version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
    }

    /// Nil without a version, so a bundle without one shows no line. A missing or blank build
    /// leaves the parentheses out of the tooltip.
    static func label(version: String?, build: String?) -> Label? {
        guard let version = version?.trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty else { return nil }
        let build = build?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Label(text: "v\(version)", tooltip: build.isEmpty ? "Version \(version)" : "Version \(version) (\(build))")
    }

    var body: some View {
        if let label {
            Text(label.text)
                .font(SettingsFont.sidebarDetail)
                .monospacedDigit()
                .foregroundStyle(SettingsColor.text2)
                .help(label.tooltip)
                .accessibilityLabel(label.tooltip)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.vertical, SettingsSpacing.s3)
        }
    }
}

struct UpdateVersionBadge: View {
    let version: String

    var body: some View {
        Text(version)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color(nsColor: .systemBlue), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
            .lineLimit(1)
            .accessibilityLabel("Update available, version \(version)")
    }
}

/// The root view of the Settings window: an optional save warning above a sidebar and a page.
///
/// The current page, its history, and the search text live only in this view's state.
struct SettingsView: View {
    @Bindable var model: BetterTileModel
#if !DEBUG
    @Bindable var updatePresentation: UpdatePresentationModel
    @Binding var automaticallyChecksForUpdates: Bool
    let checkForUpdates: () -> Void
#endif
    let openSetup: () -> Void

    @State private var navigator: SettingsNavigator
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var lookupPhrase: String
    /// One editor for the whole life of the window, so an unsaved draft survives page changes.
    @State private var layoutEditor: SavedLayoutEditor
    @State private var workspaceEditor = WorkspaceSettingsEditor()
    @FocusState private var finderHasFocus: Bool

#if DEBUG
    init(
        model: BetterTileModel,
        openSetup: @escaping () -> Void,
        selection: SettingsDestination = .general,
        search: String = "",
        layoutEditor: SavedLayoutEditor = SavedLayoutEditor()
    ) {
        self.model = model
        self.openSetup = openSetup
        _navigator = State(initialValue: SettingsNavigator(page: selection))
        _lookupPhrase = State(initialValue: search)
        _layoutEditor = State(initialValue: layoutEditor)
    }
#else
    init(
        model: BetterTileModel,
        updatePresentation: UpdatePresentationModel,
        automaticallyChecksForUpdates: Binding<Bool>,
        checkForUpdates: @escaping () -> Void,
        openSetup: @escaping () -> Void,
        selection: SettingsDestination = .general,
        search: String = "",
        layoutEditor: SavedLayoutEditor = SavedLayoutEditor()
    ) {
        self.model = model
        self.updatePresentation = updatePresentation
        _automaticallyChecksForUpdates = automaticallyChecksForUpdates
        self.checkForUpdates = checkForUpdates
        self.openSetup = openSetup
        _navigator = State(initialValue: SettingsNavigator(page: selection))
        _lookupPhrase = State(initialValue: search)
        _layoutEditor = State(initialValue: layoutEditor)
    }
#endif

    private var page: SettingsDestination {
        get { navigator.page }
        nonmutating set { navigator.page = newValue }
    }

    var body: some View {
        let matches = SettingsDestination.matchingPages(for: lookupPhrase)
        NavigationSplitView(columnVisibility: $columns) {
            sidebarColumn(matches: matches)
        } detail: {
            detailColumn(nothingMatches: matches.isEmpty)
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: columns) { _, shown in
            // The page header sits beside the window buttons, which stay over the sidebar
            // only while it shows, so the sidebar never collapses.
            if shown != .all { columns = .all }
        }
        .frame(minWidth: 980, maxWidth: .infinity, minHeight: 640, maxHeight: .infinity)
        // The page layer lies behind the whole split view, from the window top. Where AppKit puts
        // the page column then does not matter: the title-bar band over the page is always covered,
        // and the system sidebar material lies over the same layer as before.
        .background { SettingsContentBackground().ignoresSafeArea() }
        .font(.system(size: 13))
        .controlSize(.regular)
        .background(FindShortcutCatcher { finderHasFocus = true })
        .onChange(of: lookupPhrase) { _, _ in
            // A move made by the search is not a visit, so Back skips it.
            if !matches.contains(page), let first = matches.first {
                navigator.replacePage(with: first)
            }
        }
        .onChange(of: navigator.page) { _, shown in
            // Back and forward can return to a page the current search hides.
            if !shown.matchesSearch(lookupPhrase) { lookupPhrase = "" }
        }
        .onChange(of: model.requestedSettingsDestination, initial: true) { _, request in
            guard let request else { return }
            if request == .workspaces, let draft = model.workspaceRuntime?.takeContinuityRequest() {
                workspaceEditor.open(draft)
            }
            show(request)
            model.requestedSettingsDestination = nil
        }
    }

    /// Empties the search and selects `destination` in the same update.
    private func show(_ destination: SettingsDestination) {
        lookupPhrase = ""
        page = destination
    }

    // MARK: Sidebar

    private func sidebarColumn(matches: [SettingsDestination]) -> some View {
        let shownGroups = matches.count == SettingsDestination.allCases.count
            ? SidebarGroup.all : SidebarGroup.all.compactMap { $0.narrowed(to: matches) }
        return VStack(spacing: 0) {
            SettingsSidebarBrand()
            SettingsFinderBox(focus: $finderHasFocus, phrase: $lookupPhrase)
            List(selection: $navigator.page) {
                ForEach(shownGroups) { group in
                    Section {
                        ForEach(group.members) { destination in
                            sidebarRow(destination)
                                .tag(destination)
                                .listRowBackground(SidebarSelectionPill(destination: destination, navigator: navigator))
                        }
                    } header: {
                        Text(group.heading)
                            .font(SettingsFont.sidebarHeading)
                            .foregroundStyle(SettingsColor.text2)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .background(SidebarHighlightRemover())
            .background(SidebarSplitLock())
            .overlay {
                if matches.isEmpty {
                    ContentUnavailableView.search(text: lookupPhrase)
                        .padding(.horizontal, 8)
                }
            }
            SettingsVersionFooter()
        }
        .background { SidebarOpaqueBackground().ignoresSafeArea() }
        .navigationSplitViewColumnWidth(min: 198, ideal: 210, max: 240)
    }

    private func sidebarRow(_ destination: SettingsDestination) -> some View {
        SettingsSidebarRow(
            destination: destination,
            navigator: navigator,
            count: sidebarCount(destination),
            state: sidebarState(destination)
        )
    }

    private func sidebarCount(_ destination: SettingsDestination) -> Int? {
        SettingsSidebarMarks.count(for: destination, model: model)
    }

    private func sidebarState(_ destination: SettingsDestination) -> SidebarStateDot.State? {
#if DEBUG
        let update: String? = nil
#else
        let update = updatePresentation.state.availableUpdate?.displayVersion
#endif
        return SettingsSidebarMarks.state(
            for: destination, hasAccessibility: model.hasAccessibilityPermission, availableUpdate: update)
    }

    // MARK: Detail

    @ViewBuilder private func detailColumn(nothingMatches: Bool) -> some View {
        Group {
            if nothingMatches {
                VStack(spacing: 0) {
                    // The save warning stays in view while no page matches the search.
                    SaveBlockedStrip()
                    ContentUnavailableView {
                        Label("No Matching Settings", systemImage: "magnifyingglass")
                    } description: {
                        Text("No settings page matches “\(lookupPhrase)”.")
                    } actions: {
                        Button("Clear Search") { lookupPhrase = "" }
                    }
                    // Takes the rest of the column, so the strip stays at its top.
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if page != .savedLayouts {
                        SettingsPageHeader(destination: page)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, SettingsSpacing.s6)
                            .padding(.top, SettingsPageHeader.topInset)
                            .padding(.bottom, SettingsPageHeader.bottomInset)
                        // Saved Layouts draws its own header, with the strip under it.
                        SaveBlockedStrip()
                    }
                    // A zero minimum keeps a page's own minimum size out of the window's layout. Without
                    // it, a page that measures taller than the window pushes the whole split view up
                    // under the title bar, and its top can no longer be reached.
                    pageContent
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                        .modifier(ScrollEdgeFadeIfScrolling(isOn: page.scrollsUnderTheShellHeader))
                }
                // The header sits in the title-bar band, beside the window buttons over the sidebar.
                .ignoresSafeArea(.container, edges: .top)
                .background(alignment: .top) {
                    // Every empty part of the band, around the header and in a page's own header
                    // (Saved Layouts), moves the window. The page title does the same itself.
                    Color.clear
                        .frame(height: SettingsPageHeader.bandHeight)
                        .modifier(SettingsWindowDragArea())
                        .ignoresSafeArea(.container, edges: .top)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.settingsNavigator, navigator)
        .environment(\.settingsSaveBlockedReason, model.configurationSaveBlockedReason)
    }

    private var generalLinks: GeneralLinkActions { GeneralLinkActions(show: show) }

    @ViewBuilder private var pageContent: some View {
        switch page {
        case .general:
#if DEBUG
            GeneralSettings(
                model: model,
                openSetup: openSetup,
                search: lookupPhrase,
                openShortcuts: generalLinks.openShortcuts,
                openSnapZones: generalLinks.openSnapZones,
                openWindowLayout: generalLinks.openWindowLayout
            )
#else
            GeneralSettings(
                model: model,
                updatePresentation: updatePresentation,
                automaticallyChecksForUpdates: $automaticallyChecksForUpdates,
                checkForUpdates: checkForUpdates,
                openSetup: openSetup,
                search: lookupPhrase,
                openShortcuts: generalLinks.openShortcuts,
                openSnapZones: generalLinks.openSnapZones,
                openWindowLayout: generalLinks.openWindowLayout
            )
#endif
        case .windowLayout: WindowLayoutSettings(model: model)
        case .shortcuts: ShortcutsSettings(model: model)
        case .snapZones: ZoneSettings(model: model)
        case .menuBar: MenuBarSettings(model: model)
        case .layoutWheel: LayoutWheelSettings(model: model)
        case .applicationRules: ApplicationRuleSettings(model: model)
        case .workspaces, .windowSwitcher, .windowPreviews, .desktopBar:
            if let runtime = model.workspaceRuntime {
                if page == .workspaces {
                    WorkspaceSettingsPage(runtime: runtime, editor: workspaceEditor)
                } else {
                    SwitchingSettings(runtime: runtime, page: page, show: show)
                        .id(page)
                }
            } else {
                ContentUnavailableView("Settings unavailable", systemImage: "macwindow")
            }
        case .savedLayouts:
            SavedLayoutSettings(editor: layoutEditor, model: model, displayTriggers: model.displayTriggerStore)
        }
    }
}

private struct ScrollEdgeFadeIfScrolling: ViewModifier {
    let isOn: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if isOn { content.modifier(SettingsScrollEdgeFade()) } else { content }
    }
}

/// A titled run of pages in the sidebar.
private struct SidebarGroup: Identifiable {
    let heading: String
    let members: [SettingsDestination]

    var id: String { heading }

    /// Keep the group order stable as the search narrows the sidebar.
    static let all: [SidebarGroup] = [
        SidebarGroup(heading: "Essentials", members: [.general]),
        SidebarGroup(heading: "Window Management", members: SettingsDestination.windowManagementDestinations),
        SidebarGroup(heading: "Switching & Dock", members: SettingsDestination.switchingDestinations),
        SidebarGroup(heading: "Advanced", members: [.applicationRules]),
    ]

    /// Keep sidebar order and omit headings without rows.
    func narrowed(to matches: [SettingsDestination]) -> SidebarGroup? {
        let kept = members.filter(matches.contains)
        return kept.isEmpty ? nil : SidebarGroup(heading: heading, members: kept)
    }
}

/// The Settings window's title bar. The page header sits in the title-bar band, beside the window
/// buttons, so the bar shows no title and draws no background.
enum SettingsWindowChrome {
    static let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]

    /// A window for `host` with the Settings title bar. `make` builds the window around the
    /// controller; tests pass their own window class.
    @MainActor static func makeWindow(
        host: NSHostingController<some View>,
        make: (NSViewController) -> NSWindow = { NSWindow(contentViewController: $0) }
    ) -> NSWindow {
        // A hosting controller that becomes a window's content view controller passes its view's
        // navigation title and toolbar items to the window: `sceneBridgingOptions` becomes `.all`
        // unless it was set. The shell uses neither, so SwiftUI must never add a toolbar or show
        // the title. Set before the window exists, so SwiftUI never bridges either one.
        host.sceneBridgingOptions = []
        let window = make(host)
        window.styleMask = styleMask
        // The page header names the page; the title stays for the Window menu and Mission Control.
        window.titleVisibility = .hidden
        // A transparent title bar keeps an empty bar from banding the top of the page column.
        window.titlebarAppearsTransparent = true
        return window
    }

    /// The name under which AppKit keeps the Settings window's frame.
    static let frameAutosaveName = "BetterTileSettingsWindow"

    /// The Settings window exactly as `showSettings()` builds it, before it is placed and shown.
    /// Tests pass their own `make` and autosave name; everything else is the app's.
    @MainActor static func makeSettingsWindow(
        host: NSHostingController<some View>,
        title: String,
        frameAutosaveName: String = frameAutosaveName,
        make: (NSViewController) -> NSWindow = { NSWindow(contentViewController: $0) }
    ) -> NSWindow {
        let window = makeWindow(host: host, make: make)
        window.title = title
        // Full-size content includes the title bar, where the page header sits. 1060 × 812 is the
        // first size. The hosting controller replaces this minimum with the view's own (980 × 640
        // plus the title bar, 980 × 672 today), as it does on main.
        window.contentMinSize = NSSize(width: 980, height: 692)
        window.setContentSize(NSSize(width: 1060, height: 812))
        window.isReleasedWhenClosed = false
        ApplicationWindowPresentation.configure(window)
        window.setFrameAutosaveName(frameAutosaveName)
        return window
    }

    /// Activates the app and brings `window` to the front, as `showSettings()` does. A new window is
    /// placed first; `place` centres it unless a test gives a screen of its own.
    @MainActor static func present(_ window: NSWindow, created: Bool,
                                   place: (NSWindow) -> Void = { $0.center() }) {
        NSApp.activate(ignoringOtherApps: true)
        if created { place(window) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }
}

/// The Settings instance the user last chose on one desktop. A desktop
/// change suspends this choice. Only an explicit choice replaces it.
@MainActor final class SettingsForeground {
    struct Snapshot {
        var number: Int
        var display: DisplayID
        var space: NativeSpaceID?
        var frame: BTRect
        var isOnActiveSpace = true
        var canOrder = true
        var isKey = true
    }

    var read: () -> Snapshot? = { nil }
    var isCovered: (BTRect) -> Bool = { _ in true }
    var repair: (BTRect) -> Void = { _ in }
    private var overlaps: [BTRect] = []
    private var choice: Snapshot?
    private var settling = false
    private var activatedDuringChange = false
    private var away = false
    private var monitor: Any?
    private var pending: Task<Void, Never>?

    /// Owned Settings UI only. The key window, app activation, level and
    /// desktop stay unchanged. A child sheet or key popover owns its order.
    func track(_ window: NSWindow, space: @escaping (DisplayID) -> NativeSpaceID?) {
        read = { [weak window, weak self] in
            guard let window, !NSApp.isHidden, !window.isMiniaturized else { return nil }
            // AppKit can stop reporting a screen for a window on another
            // desktop. Only remember the departure until there is live evidence.
            if !window.isOnActiveSpace, var suspended = self?.choice, suspended.number == window.windowNumber {
                suspended.isOnActiveSpace = false
                suspended.canOrder = false
                suspended.isKey = false
                return suspended
            }
            guard window.isVisible, let main = NSScreen.screens.first,
                  let number = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return nil }
            let display = DisplayID(rawValue: number.stringValue)
            return Snapshot(number: window.windowNumber, display: display, space: space(display),
                            frame: CoordinateConverter.toTopLeft(window.frame, mainScreenFrame: main.frame),
                            isOnActiveSpace: window.isOnActiveSpace,
                            canOrder: window.isVisible && window.attachedSheet == nil && NSApp.modalWindow == nil
                                && (NSApp.keyWindow == nil || NSApp.keyWindow === window) && !window.inLiveResize,
                            isKey: window.isKeyWindow)
        }
        isCovered = { [weak window] overlap in
            guard let window, let main = NSScreen.screens.first else { return false }
            let rect = CoordinateConverter.toAppKit(overlap, mainScreenFrame: main.frame)
            let top = NSWindow.windowNumber(at: NSPoint(x: rect.midX, y: rect.midY), belowWindowWithWindowNumber: 0)
            return top > 0 && top != window.windowNumber
        }
        repair = { [weak window] _ in window?.orderFrontRegardless() }
        selected()
        guard choice != nil, monitor == nil else { return }
        // The global monitor excludes our own windows and their children.
        // It consumes no events and observes no keys or pointer motion.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.clickedOutside() }
        }
    }

    func selected() {
        guard let current = read(), current.isOnActiveSpace, current.isKey, current.number > 0 else { return }
        cancelRepair()
        choice = current
        settling = false
        activatedDuringChange = false
        away = false
    }

    func clear() {
        cancelRepair()
        choice = nil
        settling = false
        activatedDuringChange = false
        away = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func clickedOutside() {
        guard choice != nil, read()?.isOnActiveSpace == true else { return }
        clear()
    }

    func otherAppActivated() {
        guard choice != nil else { return }
        // The regular app can activate before AppKit marks Settings as
        // present on the destination. Resolve that choice at settlement.
        if settling { activatedDuringChange = true }
        else { clickedOutside() }
    }

    func changingSpace() {
        guard choice != nil else { return }
        cancelRepair()
        settling = true
    }

    func settled() {
        guard settling, let choice else { return }
        settling = false
        let anotherAppWon = activatedDuringChange
        activatedDuringChange = false
        guard let current = read(), current.number == choice.number else { clear(); return }
        guard current.isOnActiveSpace, current.display == choice.display, current.space == choice.space else {
            away = true
            return
        }
        // An activation confined to a different desktop cannot clear
        // the user's choice here. An activation on the way back wins.
        if anotherAppWon { clear(); return }
        let returning = away
        away = false
        guard returning else { return }
        // Never infer a cross-desktop choice from an unknown Space.
        guard current.space != nil || current.isKey else { clear(); return }
        // A sidebar can be covered while the centre stays visible. The
        // Space change cancelled pending work, so this starts a new batch.
        scheduleRepair(overlap: current.frame, returning: true)
    }

    private var active: Snapshot? {
        guard !settling, !away, let choice, let current = read(),
              current.isOnActiveSpace, current.number == choice.number, current.display == choice.display,
              current.space == choice.space else { return nil }
        return current
    }

    var protectsSettings: Bool { active != nil }

    func willPlace(_ placements: [Placement]) {
        guard let current = active, current.canOrder else { return }
        for placement in placements {
            if let overlap = current.frame.intersection(placement.frame) { scheduleRepair(overlap: overlap) }
        }
    }

    private func scheduleRepair(overlap: BTRect, returning: Bool = false) {
        // An early placement may stay behind Settings while a later one
        // covers it. Keep each distinct intersection until the batch ends.
        if !overlaps.contains(overlap) { overlaps.append(overlap) }
        guard pending == nil else { return }
        pending = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            pending = nil
            let areas = overlaps
            overlaps.removeAll()
            guard let current = active, current.canOrder else { return }
            if returning {
                repair(current.frame)
                return
            }
            for area in areas {
                guard let covered = current.frame.intersection(area), isCovered(covered) else { continue }
                repair(covered)
                break
            }
        }
    }

    private func cancelRepair() {
        pending?.cancel()
        pending = nil
        overlaps.removeAll()
    }

    isolated deinit {
        pending?.cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}

/// With Reduce Transparency on, the sidebar's own opaque colour; otherwise nothing, so the
/// system sidebar glass shows.
struct SidebarOpaqueBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency { SettingsColor.sidebarOpaque } else { Color.clear }
    }
}

/// The BetterTile mark and name at the top of the sidebar, as in the menu bar panel's header.
struct SettingsSidebarBrand: View {
    var body: some View {
        HStack(spacing: 8) {
            BrandPaneMark()
            Text("BetterTile")
                .font(.system(size: 15, weight: .semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        // Below the window buttons; the page title sits higher, in the title-bar band.
        .padding(.top, 8)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
    }
}

/// The rounded find box at the top of the sidebar. It edits the phrase that filters the pages.
private struct SettingsFinderBox: View {
    var focus: FocusState<Bool>.Binding
    @Binding var phrase: String

    var body: some View {
        HStack(alignment: .center, spacing: 5) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search settings", text: $phrase)
                .focused(focus)
                .textFieldStyle(.plain)
                .onExitCommand(perform: erase)
                .accessibilityLabel("Search settings")
            PhraseEraser(isShown: !phrase.isEmpty, erase: erase)
        }
        .modifier(FinderBoxChrome())
    }

    private func erase() {
        phrase = ""
    }
}

/// The × at the trailing end of the find box. It takes no room while the box is empty.
private struct PhraseEraser: View {
    let isShown: Bool
    let erase: () -> Void

    var body: some View {
        if isShown {
            Button(action: erase) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear search")
        }
    }
}

/// The find box's rounded backing and the margins that seat it in the sidebar.
private struct FinderBoxChrome: ViewModifier {
    private static let inner = EdgeInsets(top: 5, leading: 7, bottom: 5, trailing: 7)
    private static let outer = EdgeInsets(top: 8, leading: 10, bottom: 4, trailing: 10)

    func body(content: Content) -> some View {
        content
            .padding(Self.inner)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(.background)
            }
            .padding(Self.outer)
    }
}

/// The warning strip under the page header while the configuration cannot be written to disk. It shows on
/// every page, from the `settingsSaveBlockedReason` environment value, and draws nothing while saving works.
struct SaveBlockedStrip: View {
    @Environment(\.settingsSaveBlockedReason) private var reason

    var body: some View {
        if let reason {
            HStack(alignment: .center, spacing: SettingsSpacing.s3) {
                Image(systemName: "exclamationmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, SettingsColor.attention)
                    .font(.system(size: SettingsMetrics.noticeSymbol))
                    .accessibilityHidden(true)
                // An ideal width of zero keeps a long reason from widening the window; it wraps instead.
                Text(reason)
                    .font(SettingsFont.control)
                    .foregroundStyle(SettingsColor.text1)
                    .lineLimit(4)
                    .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .help(reason)
            }
            .padding(.horizontal, SettingsSpacing.s4)
            .padding(.vertical, SettingsSpacing.s2)
            .background(SettingsColor.attention.opacity(0.15), in: .settings(SettingsRadius.tile))
            .padding(.horizontal, SettingsSpacing.s6)
            .padding(.top, SettingsSpacing.s2)
        }
    }
}

/// Moves focus to the Settings search field on ⌘F while its window is key.
///
/// A window offers every key equivalent to its views before the menus, so an invisible view can
/// answer ⌘F without a menu item, a button or a Tab stop.
struct FindShortcutCatcher: NSViewRepresentable {
    let focusSearch: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onFind = focusSearch
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onFind = focusSearch
    }

    final class CatcherView: NSView {
        var onFind: (() -> Void)?

        override var acceptsFirstResponder: Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard FindShortcutCatcher.isFindShortcut(event), let onFind else {
                return super.performKeyEquivalent(with: event)
            }
            onFind()
            return true
        }
    }

    /// True for the key press macOS matches to a ⌘F menu shortcut on the current layout.
    ///
    /// The match uses `characters`, which carries the layout's Command-key character: "f" for
    /// the F key on Russian or Greek, and for the QWERTY F key on "Dvorak – QWERTY ⌘".
    /// `charactersIgnoringModifiers` would give "а", "φ" or "u" there instead.
    static func isFindShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        return modifiers == .command && event.characters?.lowercased() == "f"
    }
}

/// The same native Label is used by every Settings sidebar row: the page's outline glyph in its
/// colour, then its name.
struct SettingsSidebarLabel: View {
    let destination: SettingsDestination
    /// The title's weight. The sidebar's label style sets the title font, so the weight goes on
    /// the title text itself.
    var weight: Font.Weight = .regular

    var body: some View {
        Label {
            Text(destination.rawValue)
                .font(SettingsFont.sidebarRow)
                .fontWeight(weight)
        } icon: {
            SidebarGlyph(destination: destination)
        }
        .sidebarWeightTestHook(destination, weight)
    }
}

/// Records the weight each sidebar label draws with, through the `settingsSidebarWeightProbe` environment
/// value. A test sets its own probe on the window it hosts. Like `SettingsRowProbe`, only builds with
/// `BETTERTILE_TEST_HOOKS` record into it.
@MainActor final class SettingsSidebarWeightProbe {
    private(set) var weights: [SettingsDestination: Font.Weight] = [:]

    func record(_ destination: SettingsDestination, _ weight: Font.Weight) {
        weights[destination] = weight
    }
}

private struct SidebarWeightRecorder: ViewModifier {
    let destination: SettingsDestination
    let weight: Font.Weight
    @Environment(\.settingsSidebarWeightProbe) private var probe

    func body(content: Content) -> some View {
        content.onChange(of: weight, initial: true) { _, weight in probe?.record(destination, weight) }
    }
}

extension View {
    /// Records `weight` for `destination` in the test's sidebar weight probe. It does nothing outside tests.
    func sidebarWeightTestHook(_ destination: SettingsDestination, _ weight: Font.Weight) -> some View {
#if BETTERTILE_TEST_HOOKS
        modifier(SidebarWeightRecorder(destination: destination, weight: weight))
#else
        self
#endif
    }
}

extension EnvironmentValues {
    /// A test's probe for the sidebar label weights inside this view. Nil outside tests.
    @Entry var settingsSidebarWeightProbe: SettingsSidebarWeightProbe? = nil
}

/// What a sidebar row shows after its name.
enum SettingsSidebarMarks {
    /// The number after Saved Layouts and Per-App Rules, or nil to show none.
    static func count(for destination: SettingsDestination, layouts: Int, rules: Int) -> Int? {
        let count = switch destination {
        case .savedLayouts: layouts
        case .applicationRules: rules
        default: 0
        }
        return count > 0 ? count : nil
    }

    /// The count for a row, from the app's watched Saved Layouts catalog and the configuration.
    /// The catalog follows layouts added or removed outside Settings; nothing is read from disk here.
    /// Like the Saved Layouts page, the count includes files that cannot be read.
    @MainActor static func count(for destination: SettingsDestination, model: BetterTileModel) -> Int? {
        count(for: destination, layouts: model.savedLayoutActions.libraryFileCount,
              rules: model.configuration.applicationRules.ruledBundleIdentifiers.count)
    }

    /// The state dot after General: a missing permission first, then an available update.
    static func state(for destination: SettingsDestination, hasAccessibility: Bool,
                      availableUpdate: String?) -> SidebarStateDot.State? {
        guard destination == .general else { return nil }
        if !hasAccessibility { return .problem("Accessibility access needed") }
        if let availableUpdate { return .update(version: availableUpdate) }
        return nil
    }
}

/// One sidebar row: the label, then a state dot or a count at the trailing edge.
///
/// The row reads the selection from the navigator itself. The list keeps row views between
/// updates, so a selection passed in from the parent can leave an old row's weight behind.
struct SettingsSidebarRow: View {
    let destination: SettingsDestination
    let navigator: SettingsNavigator
    let count: Int?
    let state: SidebarStateDot.State?

    private var isSelected: Bool { navigator.page == destination }

    var body: some View {
        HStack(spacing: SettingsSpacing.s1) {
            SettingsSidebarLabel(destination: destination, weight: isSelected ? .semibold : .regular)
                .foregroundStyle(SettingsColor.text1)
            Spacer(minLength: SettingsSpacing.s1)
            if let state {
                SidebarStateDot(state: state)
            } else if let count {
                Text(count, format: .number)
                    .font(SettingsFont.sidebarDetail)
                    .monospacedDigit()
                    .foregroundStyle(SettingsColor.text2)
                    .accessibilityLabel(Self.countDescription(count, for: destination))
            }
        }
        .frame(minHeight: SettingsMetrics.sidebarRowHeight - 8)
    }

    /// What the count means, for assistive technology: "1 layout", "3 rules".
    static func countDescription(_ count: Int, for destination: SettingsDestination) -> String {
        let noun = destination == .savedLayouts ? "layout" : "rule"
        return "\(count) \(noun)\(count == 1 ? "" : "s")"
    }
}

/// An 8 pt dot after a sidebar row that needs attention. Its tooltip says why.
struct SidebarStateDot: View {
    enum State: Equatable {
        case problem(String)
        case update(version: String)

        var explanation: String {
            switch self {
            case let .problem(reason): reason
            case let .update(version): "Update available, version \(version)"
            }
        }
    }

    let state: State

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .help(state.explanation)
            .accessibilityLabel(state.explanation)
    }

    private var color: Color {
        switch state {
        case .problem: SettingsColor.problem
        case .update: Color.accentColor
        }
    }
}

/// The floating glass pill behind the selected sidebar row. Other rows get no background.
struct SidebarSelectionPill: View {
    let destination: SettingsDestination
    let navigator: SettingsNavigator

    var body: some View {
        Color.clear
            .settingsSelection(.navigation, isSelected: navigator.page == destination,
                               in: RoundedRectangle.settings(SettingsRadius.tile))
            .padding(.horizontal, 10)
            .padding(.vertical, 1)
    }
}

/// Lets an area without buttons act as the title bar: dragging moves the window, also with the
/// first click on an inactive window, and a double click does what the person chose for a
/// title-bar double click.
///
/// Never apply it to a view that contains buttons. Its gestures would run alongside theirs: a
/// quick double click on Back would also zoom, and the first click on an inactive window would
/// press the button. The shell puts it on the empty band behind the header and on the page title.
struct SettingsWindowDragArea: ViewModifier {
    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            // The whole band answers a double click, the top strip included. Live check of
            // db2778c2: in this window AppKit does nothing for a double click in its own title-bar
            // strip (the SwiftUI content takes the click there), so this handler is the only one
            // that acts and each double click gives exactly one zoom or minimize.
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                TitleBarDoubleClickAction.current.perform(on: NSApp.currentEvent?.window)
            })
            .allowsWindowActivationEvents(true)
    }
}

/// What a double click on a title bar does, from System Settings › Desktop & Dock.
enum TitleBarDoubleClickAction: Equatable {
    case zoom, minimize, none

    /// Reads the global preference: "Minimize", "None", or anything else for Zoom (the macOS
    /// default). "Fill" also zooms: AppKit has no public API for the system's Fill, and Zoom is
    /// the closest public action. Without the preference, the older minimize switch decides.
    static func action(preference: String?, legacyMinimize: Bool) -> Self {
        switch preference {
        case "Minimize": .minimize
        case "None": .none
        case .some: .zoom
        case nil: legacyMinimize ? .minimize : .zoom
        }
    }

    /// The user's setting. `UserDefaults.standard` already searches the global domain.
    static var current: Self {
        let defaults = UserDefaults.standard
        return action(preference: defaults.string(forKey: "AppleActionOnDoubleClick"),
                      legacyMinimize: defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick"))
    }

    @MainActor func perform(on window: NSWindow?) {
        guard let window else { return }
        switch self {
        case .zoom: window.performZoom(nil)
        case .minimize: window.performMiniaturize(nil)
        case .none: break
        }
    }
}

/// Keeps the sidebar column shown and the window size fixed when the divider moves.
///
/// The SwiftUI split view lets its sidebar collapse when the divider is dragged fully left. The
/// shell shows it again at once, and the split view then widened the window by the sidebar's width
/// (1060 to 1271 pt in the live check). This view finds the split view item that holds the sidebar
/// and sets two public `NSSplitViewItem` properties: the item cannot collapse, and any change of
/// its size resizes the page column, never the window. If the item is not found, the shell's
/// visibility reset still keeps the sidebar shown.
struct SidebarSplitLock: NSViewRepresentable {
    func makeNSView(context: Context) -> LockView { LockView() }

    func updateNSView(_ view: LockView, context: Context) {
        view.lockSoon()
    }

    final class LockView: NSView {
        private weak var item: NSSplitViewItem?
        private var observations: [NSKeyValueObservation] = []
        private var pendingSearch: Timer?
        private var attempts = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            lockSoon()
        }

        func lockSoon() {
            guard item == nil, window != nil, pendingSearch == nil else { return }
            attempts = 0
            scheduleSearch(after: 0)
        }

        private func scheduleSearch(after delay: TimeInterval) {
            let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.search() }
            }
            pendingSearch = timer
            RunLoop.main.add(timer, forMode: .common)
        }

        private func search() {
            pendingSearch = nil
            guard item == nil, window != nil else { return }
            if let found = sidebarItem() {
                lock(found)
            } else if attempts < 40 {
                attempts += 1
                scheduleSearch(after: 0.05)
            }
        }

        /// The split view item whose view contains this view, in the nearest enclosing split view.
        private func sidebarItem() -> NSSplitViewItem? {
            var ancestor = superview
            while let current = ancestor {
                if let split = current as? NSSplitView,
                   let controller = split.delegate as? NSSplitViewController {
                    return controller.splitViewItems.first { isDescendant(of: $0.viewController.view) }
                }
                ancestor = current.superview
            }
            return nil
        }

        private func lock(_ found: NSSplitViewItem) {
            item = found
            Self.apply(to: found)
            // SwiftUI may set the item up again when it updates the split view; keep both settings.
            observations = [
                found.observe(\.canCollapse, options: [.new]) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.reapply() }
                },
                found.observe(\.collapseBehavior, options: [.new]) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.reapply() }
                },
            ]
        }

        private func reapply() {
            if let item { Self.apply(to: item) }
        }

        private static func apply(to item: NSSplitViewItem) {
            if item.canCollapse { item.canCollapse = false }
            if item.collapseBehavior != .preferResizingSiblingsWithFixedSplitView {
                item.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
            }
            if item.isCollapsed { item.isCollapsed = false }
        }
    }
}

/// Turns off the sidebar list's own selection highlight, so only `SidebarSelectionPill` marks the
/// selected row. Selection, keyboard moves, and accessibility stay the list's own.
///
/// SwiftUI draws a sidebar `List` with a source-list `NSOutlineView`. This view sits behind that
/// list, finds the source-list outline whose scroll view covers it, and sets the public
/// `selectionHighlightStyle`. Any other list, such as one on a page, is left alone. If no such
/// outline is found, the native highlight stays, under the pill.
struct SidebarHighlightRemover: NSViewRepresentable {
    func makeNSView(context: Context) -> FinderView { FinderView() }

    func updateNSView(_ view: FinderView, context: Context) {
        view.removeHighlightSoon()
    }

    final class FinderView: NSView {
        private weak var outline: NSOutlineView?
        private var observation: NSKeyValueObservation?
        private var pendingSearch: Timer?
        private var attempts = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeHighlightSoon()
        }

        /// Starts a search unless one is pending or the outline is already adopted.
        func removeHighlightSoon() {
            guard outline == nil, window != nil, pendingSearch == nil else { return }
            attempts = 0
            scheduleSearch(after: 0)
        }

        /// The list's AppKit views can arrive after this view, so the search retries for a moment.
        /// A run-loop timer also fires while the run loop turns inside other main-thread work.
        private func scheduleSearch(after delay: TimeInterval) {
            let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.search() }
            }
            pendingSearch = timer
            RunLoop.main.add(timer, forMode: .common)
        }

        private func search() {
            pendingSearch = nil
            guard outline == nil, window != nil else { return }
            if let found = findSidebarOutline() {
                adopt(found)
            } else if attempts < 40 {
                attempts += 1
                scheduleSearch(after: 0.05)
            }
        }

        private func adopt(_ found: NSOutlineView) {
            outline = found
            found.selectionHighlightStyle = .none
            // SwiftUI may set the style again when it updates the list; keep it off.
            observation = found.observe(\.selectionHighlightStyle, options: [.new]) { outline, _ in
                MainActor.assumeIsolated {
                    if outline.selectionHighlightStyle != .none { outline.selectionHighlightStyle = .none }
                }
            }
        }

        /// The source-list outline whose scroll view covers this view's centre, searched from the
        /// nearest ancestor outwards.
        private func findSidebarOutline() -> NSOutlineView? {
            guard window != nil, bounds.width > 0, bounds.height > 0 else { return nil }
            let centre = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
            var ancestor = superview
            for _ in 0 ..< 4 {
                guard let current = ancestor else { return nil }
                if let match = Self.outlines(in: current).first(where: { Self.isSidebar($0, covering: centre) }) {
                    return match
                }
                ancestor = current.superview
            }
            return nil
        }

        static func isSidebar(_ outline: NSTableView, covering point: NSPoint) -> Bool {
            guard outline.style == .sourceList, let scroll = outline.enclosingScrollView else { return false }
            return scroll.convert(scroll.bounds, to: nil).contains(point)
        }

        private static func outlines(in view: NSView) -> [NSOutlineView] {
            if let outline = view as? NSOutlineView { return [outline] }
            return view.subviews.flatMap { outlines(in: $0) }
        }
    }
}

/// A license file shipped in the application's resources.
enum LegalDocument: String, CaseIterable, Identifiable {
    case license = "LICENSE"
    case notices = "THIRD_PARTY_NOTICES.md"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .license: "License"
        case .notices: "Third-Party Notices"
        }
    }

    /// Nil when the file is missing, as in a SwiftPM build.
    var contents: String? {
        Bundle.main.url(forResource: rawValue, withExtension: nil)
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
}

struct LegalDocumentView: View {
    let document: LegalDocument
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Text(document.contents ?? "")
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            Divider()
            HStack {
                Text(document.title).font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 640, height: 520)
    }
}

struct StatusMessage: View {
    @Bindable var model: BetterTileModel

    var body: some View {
        if let message = model.statusMessage {
            Label(message, systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

struct SettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 16) {
            configuration.label
            Spacer(minLength: 8)
            Toggle("", isOn: configuration.$isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The pages that General's "Shortcuts" and "Snap Zones" links open.
struct GeneralLinkActions {
    let openShortcuts: () -> Void
    let openSnapZones: () -> Void
    let openWindowLayout: () -> Void

    init(show: @escaping (SettingsDestination) -> Void) {
        openShortcuts = { show(.shortcuts) }
        openSnapZones = { show(.snapZones) }
        openWindowLayout = { show(.windowLayout) }
    }
}
