// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

enum SetupPage: String {
    case welcome, accessibility, mode, features, previews, practice
    case whatsNew = "whatsnew"

    init?(diagnosticName: String) {
        let name = diagnosticName.lowercased()
        self.init(rawValue: name == "compatibility" ? "mode" : name)
    }

    @MainActor static func atLaunch(completionVersion: Int, granted: Bool) -> Self? {
        if completionVersion < 1 { return .welcome }
        if !granted { return .accessibility }
        return completionVersion < SetupAssistantView.currentVersion ? .whatsNew : nil
    }

    func afterPermissionChange(granted: Bool) -> Self {
        if granted && self == .accessibility { return .mode }
        if !granted && (self == .mode || self == .previews || self == .practice) { return .accessibility }
        return self
    }
}

struct SetupAssistantView: View {
    /// Raise it when What’s New has something to show. A user who finished an
    /// older setup then sees that page once.
    static let currentVersion = 2

    var windowTitle: String {
        page == .whatsNew ? "What’s New in \(BetterTileVariant.displayName)" : "\(BetterTileVariant.displayName) Setup"
    }

    func makeWindow(title: String) -> NSWindow {
        SettingsWindowChrome.makeGuidedWindow(
            host: NSHostingController(rootView: self), title: title,
            minimum: .init(width: 680, height: 592), size: .init(width: 760, height: 712))
    }

    private let model: BetterTileModel?
    private var granted: Bool {
#if DEBUG
        if model == nil { return preview == .granted }
#endif
        return model?.hasAccessibilityPermission == true
    }

    private var waiting: Bool {
#if DEBUG
        if model == nil { return preview == .waiting }
#endif
        return model?.isWaitingForAccessibilityPermission == true
    }
#if DEBUG
    @State private var preview: SetupPermissionPreview = .missing
    @State private var replay = 0
    @State private var reduceMotion = false
    @State private var dropTargeted = false
    @State private var dropRejected = false

    init(previewClose: @escaping () -> Void) {
        model = nil
        _page = State(initialValue: .accessibility)
        _startingMode = State(initialValue: .manual)
        _feature = State(initialValue: .snap)
        close = previewClose
    }
#endif
    @State private var page: SetupPage
    @State private var startingMode: LayoutMode
    @State private var feature: SetupFeature
    @State private var refusal: String?
    @State private var switchingPage = SwitchingPage.previews
    @State private var showCompatibility = false
    @State private var guideRequested = false
    @State private var guide: NSPanel?
    let close: () -> Void

    init(model: BetterTileModel, initialPage: SetupPage, close: @escaping () -> Void) {
        self.model = model
        let mode = model.configuration.defaultLayoutMode.availableMode
        _page = State(initialValue: initialPage == .practice && mode != .manual ? .previews : initialPage)
        _startingMode = State(initialValue: mode)
        _feature = State(initialValue: initialPage == .whatsNew ? SetupFeature.new[0] : .snap)
        self.close = close
    }

    var body: some View {
        VStack(spacing: 0) {
#if DEBUG
            if model == nil { previewControls }
#endif
            HStack {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32)
                Text(page == .whatsNew ? "What’s New in BetterTile" : "BetterTile Setup").font(.headline)
                Spacer()
                if waiting && !granted {
                    ProgressView().controlSize(.small)
                    Text("Checking for access…")
                } else if page != .whatsNew {
                    steps
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            Divider()
            ScrollView {
                Group {
                    switch page {
                    case .welcome: welcome
                    case .accessibility:
#if DEBUG
                        if model == nil { previewPage } else { accessibilityPage }
#else
                        accessibilityPage
#endif
                    case .mode: modes
                    case .features, .whatsNew: tour
                    case .previews: previewPermission
                    case .practice:
                        ResizePractice(model: model)
                    }
                }
                .frame(maxWidth: 850)
                .padding(22)
                .frame(maxWidth: .infinity)
            }
            .id(page)
            Divider()
            navigation.padding(18)
        }
        .frame(minWidth: 680, minHeight: 560)
        .guidedWindowBackground(model?.configuration.overlayAppearance ?? .init())
        .onChange(of: granted, initial: true) {
            if granted { dismissGuide() }
            page = page.afterPermissionChange(granted: granted)
        }
        .onChange(of: waiting) {
            if !waiting { dismissGuide() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)) { _ in
            updateGuide()
        }
        .onDisappear { dismissGuide() }
    }

#if DEBUG
    private var previewControls: some View {
        HStack {
            Text("Preview").bold()
            Picker("Access", selection: $preview) {
                ForEach(SetupPermissionPreview.allCases, id: \.self) { state in
                    Text(state.rawValue).tag(state)
                }
            }
            .labelsHidden()
            .frame(width: 126)
            .onChange(of: preview) {
                page = granted ? .mode : .accessibility
                dropRejected = false
                replay += 1
            }
            Toggle("Reduce Motion", isOn: $reduceMotion)
            Button("Replay") { replay += 1 }.disabled(page != .accessibility || reduceMotion)
            Spacer()
            Button("What’s New") { feature = SetupFeature.new[0]; page = .whatsNew }
            Button("Welcome") { feature = .snap; page = .welcome }
        }
        .padding(12)
        .background(.quaternary)
    }

    private var previewPage: some View {
        VStack(spacing: 16) {
            Text("Simulation only. Your Mac’s permissions won’t change.")
                .foregroundStyle(.primary.opacity(0.86))
            HStack {
                if preview == .missing {
                    Text(dropTargeted ? "Release to add the app" : "Drop the Debug app here")
                        .frame(maxWidth: .infinity)
                } else {
                    Text(BetterTileVariant.displayName)
                    Spacer()
                    Toggle("Allow", isOn: Binding(get: { granted }, set: { _ in preview = .granted }))
                        .toggleStyle(.switch)
                }
            }
            .padding(16)
            .frame(width: 410, height: 68)
            .background(Color.accentColor.opacity(dropTargeted ? 0.25 : 0.08), in: .rect(cornerRadius: 14))
            .contentShape(Rectangle())
            .dropDestination(for: URL.self) { urls, _ in
                guard preview == .missing else { return false }
                dropRejected = !SetupPermissionPreview.accepts(urls)
                guard !dropRejected else { return false }
                preview = .listed
                return true
            } isTargeted: { dropTargeted = $0 && preview == .missing }
            if dropRejected { Text("Use the BetterTile Debug row below.").foregroundStyle(.primary.opacity(0.86)) }
            if preview == .denied { Text("Access is still off. Turn on the switch to continue.") }
            AccessibilityGuide(suppressBounce: reduceMotion) { page = .welcome }
                .id(replay)
                .id(reduceMotion)
        }
    }
#endif

    private var welcome: some View {
        HStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Welcome to BetterTile").font(.largeTitle.bold())
                Text("Snap windows side by side, then drag the edge between them to resize both.")
                if !granted {
                    permissionExplanation
                    Link("How BetterTile uses access", destination: URL(string: "https://github.com/LMC-Karma/BetterTile/blob/main/SECURITY.md#permissions")!)
                }
            }
            .frame(width: 230, alignment: .leading)
            SetupClipView(clip: .hero)
        }
        .padding(.vertical, 36)
    }

    private var permissionExplanation: some View {
        Text("BetterTile needs Accessibility access to read window positions and move and resize windows. Your window information stays on this Mac.")
            .foregroundStyle(.primary.opacity(0.86))
    }

    private var accessibilityPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Turn on \(BetterTileVariant.displayName)").font(.largeTitle.bold())
            permissionExplanation
            if #available(macOS 27, *) {
                Text("In System Settings, open Privacy & Security → Device Control and Data Access.")
            } else {
                Text("In System Settings, open Privacy & Security → Accessibility.")
            }
            Text("Turn on \(BetterTileVariant.displayName) and confirm if macOS asks.")
            Text("If BetterTile is missing, drag the app from the guide into the list, or click + and choose BetterTile in Applications.")
            HStack {
                Button("Request Access…") { model?.requestAccessibilityPermission() }
                Button("Check Again") { model?.recheckAccessibilityPermission() }
            }
            Text("When access is on, return to BetterTile to choose a starting mode.").foregroundStyle(.primary.opacity(0.86))
        }
        .frame(maxWidth: 510, alignment: .leading)
    }

    private var modes: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Choose a starting mode").font(.headline)
                ForEach(LayoutMode.availableModes, id: \.self) { mode in
                    choice(mode.title, selected: startingMode == mode, action: { startingMode = mode }) {
                        LayoutGlyphView(.mode(mode), size: 24)
                    }
                }
                Text("New here? Try Manual. You can change modes later from the menu bar.")
                    .font(.callout).foregroundStyle(.primary.opacity(0.86)).padding(.top, 8)
            }
            .frame(width: 180)
            VStack(alignment: .leading, spacing: 10) {
                SetupClipView(clip: startingMode.setupClip).id(startingMode)
                Text(startingMode.setupHeading).font(.title2.bold())
                Text(startingMode.setupDescription)
                Text(startingMode == (model?.configuration.defaultLayoutMode.availableMode ?? .manual)
                     ? "Your current layout stays as it is."
                     : "This changes desktops that use your current default mode.")
                    .fontWeight(.medium)
                DisclosureGroup("Already use macOS tiling?", isExpanded: $showCompatibility) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Window → Move & Resize still works. If you prefer macOS for edge drags, turn off Drag snapping in BetterTile Settings → Snap Zones.")
                        Text("With Stage Manager on, dragging a group moves only one window. Turn Stage Manager off to use Tabbed.")
                        if model != nil {
                            Button("Open Desktop & Dock Settings") { openDesktopAndDockSettings() }
                        }
                    }
                    .padding(.top, 8)
                }
            }
        }
    }

    /// The items that the arrow buttons walk through on this page.
    private var tourItems: [SetupFeature] { page == .whatsNew ? SetupFeature.new : SetupFeature.tour }

    private var tour: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 2) {
                if page == .whatsNew {
                    Text("New in this version").font(.headline).padding(.bottom, 4)
                    ForEach(SetupFeature.new, content: tourRow)
                } else {
                    Text("Arrange windows").font(.headline).padding(.bottom, 4)
                    ForEach(SetupFeature.basics, content: tourRow)
                    Text("See and switch").font(.headline).padding(.top, 12).padding(.bottom, 4)
                    ForEach(SetupFeature.tour.filter { !SetupFeature.basics.contains($0) }, content: tourRow)
                }
            }
            .frame(width: 196)
            VStack(alignment: .leading, spacing: 10) {
                if let clip = feature.clip {
                    SetupClipView(clip: clip).id(feature)
                } else {
                    SetupFeaturePicture(feature: feature).id(feature)
                }
                Text(feature.summary).font(.title2.bold())
                Text(feature.tryIt).fixedSize(horizontal: false, vertical: true)
                if page == .whatsNew {
                    featureControls
                } else {
                    if feature.isChosenInSwitching {
                        Text("This is off at first. Turn it on in the Switching step.").fontWeight(.medium)
                    }
                    Menu("Help and Feedback") {
                        Link("Website", destination: URL(string: "https://lmc-karma.github.io/BetterTile/")!)
                        Link("Report a Bug", destination: URL(string: "https://github.com/LMC-Karma/BetterTile/issues/new?template=bug.yml")!)
                        Link("Suggest an Improvement", destination: URL(string: "https://github.com/LMC-Karma/BetterTile/issues/new?template=feature.yml")!)
                    }
                    .fixedSize()
                }
            }
        }
        .onChange(of: feature) { refusal = nil }
    }

    private func tourRow(_ item: SetupFeature) -> some View {
        choice(item.title, selected: feature == item, padding: 6, action: { feature = item }) {
            Image(systemName: item.symbol)
                .foregroundStyle(feature == item ? Color.white : item.tint)
                .frame(width: 22, height: 20)
        }
    }

    /// What’s New can turn a feature on at once, or open its settings.
    private var featureControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                if let part = feature.appFeature {
                    Toggle(part.title, isOn: Binding(
                        get: { model?.isOn(part) ?? (part == .focusEffects) },
                        set: { refusal = model?.setFeature(part, $0) }
                    ))
                    .toggleStyle(.switch)
                }
                Button("Open Settings…") {
                    model?.requestedSettingsDestination = feature.settingsPage
                    model?.openSettings()
                }
            }
            if let reason = refusal ?? feature.appFeature.flatMap({ model?.featureProblem($0) }) {
                Label(reason, systemImage: "exclamationmark.triangle").font(.callout)
            }
        }
        .padding(.top, 2)
    }

    private func choice(_ title: String, selected: Bool, padding: CGFloat = 10, action: @escaping () -> Void,
                        @ViewBuilder icon: () -> some View) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                icon()
                Text(title)
                Spacer(minLength: 0)
            }
            .padding(.vertical, padding)
            .padding(.horizontal, 10)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? Color.accentColor : .clear, in: .settings(SettingsRadius.control))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var previewPermission: some View {
        VStack(spacing: 16) {
            Text("Make switching your own").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            SwitchingGuide(runtime: model?.workspaceRuntime, page: $switchingPage)
            Text("All three are optional. Turn each part of BetterTile on or off later in Settings ▸ Features.")
                .font(.callout).foregroundStyle(.primary.opacity(0.86))
        }
    }

    private var navigation: some View {
        let next = feature.next(in: tourItems)
        return HStack(spacing: 10) {
            if page == .previews || page == .practice {
                Button(model?.configuration.setupCompletionVersion == 0 ? "Set Up Later" : "Close", action: close)
                    .keyboardShortcut(.cancelAction)
            }
            switch page {
            case .previews:
                Button("Back to Modes") { page = .mode }
                if startingMode == .manual {
                    Button("Skip Practice and Start", action: start)
                }
            case .practice:
                Button("Back to Switching") { page = .previews }
            case .features, .whatsNew:
                if let previous = feature.previous(in: tourItems) {
                    Button("Back") { feature = previous }
                } else if page == .features {
                    Button(granted ? "Back to Modes" : "Back") { page = granted ? .mode : .welcome }
                }
                if page == .whatsNew {
                    Button("Close", action: close).keyboardShortcut(.cancelAction)
                } else if next != nil {
                    if granted {
                        Button("Skip Tour") { page = .previews }
                    } else {
                        accessButton
                    }
                }
            case .welcome, .accessibility, .mode:
                Button("Set Up Later", action: close).keyboardShortcut(.cancelAction)
                Button(page == .mode ? "Take a Quick Tour" : "Preview Features") {
                    dismissGuide()
                    feature = .snap
                    page = .features
                }
            }
            Spacer()
            Group {
                if page == .features || page == .whatsNew, let next {
                    Button("Next") { feature = next }
                } else if page == .whatsNew {
                    Button("Done", action: close)
                } else if !granted {
                    accessButton
                } else if page == .welcome {
                    Button("Choose Starting Mode") { page = .mode }
                } else if page == .previews && startingMode == .manual {
                    Button("Try Two Windows") { page = .practice }
                } else if page == .previews || page == .practice {
                    Button("Start in \(startingMode.title)", action: start)
                } else {
                    Button("Continue") { page = .previews }
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func start() {
        guard let model else { close(); return }
        Self.finish(model: model, mode: startingMode, close: close)
    }

    private var steps: some View {
        let current = !granted ? 0 : page == .practice ? 3 : page == .previews ? 2 : 1
        let titles = ["Access", "Starting mode", "Switching"] + (startingMode == .manual ? ["Practice"] : [])
        return HStack(spacing: 16) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                Label(title, systemImage: index < current ? "checkmark.circle.fill"
                    : index == current ? "\(index + 1).circle.fill" : "\(index + 1).circle")
                    .fontWeight(index == current ? .semibold : .regular)
                    .foregroundStyle(index < current ? AnyShapeStyle(.green)
                        : index == current ? AnyShapeStyle(.primary) : AnyShapeStyle(.primary.opacity(0.6)))
            }
        }
    }

    @ViewBuilder private var accessButton: some View {
        if let model {
            Button("Open Accessibility Settings") {
                page = .accessibility
                guideRequested = true
                model.openAccessibilitySettings()
                updateGuide()
            }
        }
#if DEBUG
        if model == nil {
            Button(page == .accessibility ? "Simulate Grant" : "Preview Permission") {
                if page == .accessibility { preview = .granted }
                else { page = .accessibility }
            }
        }
#endif
    }

    /// What’s New opens by itself once. A user who never finished Setup still gets Setup.
    static func markWhatsNewSeen(model: BetterTileModel) {
        guard (1..<currentVersion).contains(model.configuration.setupCompletionVersion) else { return }
        model.updateConfiguration { $0.setupCompletionVersion = Self.currentVersion }
    }

    static func finish(model: BetterTileModel, mode: LayoutMode, close: () -> Void) {
        guard model.refreshPermission(recoverWindows: false) else { return }
        model.updateConfiguration { $0.setupCompletionVersion = Self.currentVersion }
        close()
        model.applyStartingMode(mode)
        model.flushConfiguration()
    }

    private func dismissGuide() {
        guideRequested = false
        guide?.close()
        guide = nil
    }

    private func updateGuide() {
        guard guideRequested else { return }
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" else {
            guide?.orderOut(nil)
            return
        }
        if guide == nil {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .floating
            panel.isExcludedFromWindowsMenu = true
            panel.hidesOnDeactivate = false
            panel.isMovableByWindowBackground = true
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            let host = NSHostingView(rootView: AccessibilityGuide { dismissGuide() })
            panel.contentView = host
            panel.setContentSize(host.fittingSize)
            if let frame = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + 16))
            }
            guide = panel
        }
        guide?.orderFrontRegardless()
    }

    private func openDesktopAndDockSettings() {
        let paneURL = URL(
            string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension"
        )!
        guard !NSWorkspace.shared.open(paneURL),
              let settingsURL = NSWorkspace.shared.urlForApplication(
                  withBundleIdentifier: "com.apple.systempreferences"
              )
        else { return }
        NSWorkspace.shared.open(settingsURL)
    }
}

#if DEBUG
enum SetupPermissionPreview: String, CaseIterable {
    case missing = "Missing", listed = "Listed", waiting = "Checking", denied = "Denied", granted = "Granted"

    static func accepts(_ urls: [URL]) -> Bool {
        urls.count == 1 && urls[0].isFileURL
            && urls[0].standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }
}

/// Runs without constructing the app model, installing event monitors or starting the updater.
@MainActor final class SetupPreviewDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = SetupAssistantView(previewClose: { NSApp.terminate(nil) })
            .makeWindow(title: "BetterTile Debug — Setup Preview")
        window.delegate = self
        window.center()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
}
#endif

/// This example is local to Setup. Only Start applies the chosen mode.
struct ResizePractice: View {
    private let configuration: BetterTileConfiguration
    let placement: String

    init(model: BetterTileModel?) {
        var current = model?.configuration ?? .init()
        if let model { current.shortcuts = model.actionShortcutBindings }
        configuration = current
        placement = Self.placement(current, failures: model?.shortcutFailures ?? [])
    }
    @State private var split = 0.5
    @GestureState private var preview: Double?
    @State private var practiced = false

    static func placement(_ configuration: BetterTileConfiguration, failures: Set<WindowAction>) -> String {
        let drag = configuration.snappingEnabled
            && configuration.snapAreaBindings.contains { $0.area == .left && $0.action == .leftHalf }
            && configuration.snapAreaBindings.contains { $0.area == .right && $0.action == .rightHalf }
        let titleBars = "Drag one title bar to the middle of the left screen edge and the other to the right."
        guard configuration.keyboardShortcutsEnabled,
              failures.isDisjoint(with: [.leftHalf, .rightHalf]),
              let left = configuration.shortcuts.first(where: { $0.action == .leftHalf })?.shortcut,
              let right = configuration.shortcuts.first(where: { $0.action == .rightHalf })?.shortcut else {
            if drag { return titleBars }
            if configuration.keyboardShortcutsEnabled {
                return "In Settings ▸ Shortcuts, choose available keys for Left Half and Right Half. Use one on each window."
            }
            return "In Settings ▸ Shortcuts, enable shortcuts and assign Left Half and Right Half. Use one on each window."
        }
        let keys = left.modifiers == [.control, .option] && right.modifiers == [.control, .option]
            && left.keyCode == 123 && right.keyCode == 124
            ? "Press Control–Option–Left Arrow in the first window and Control–Option–Right Arrow in the second."
            : "Press \(left.displayText) in the first window and \(right.displayText) in the second."
        return drag ? keys + " Or drag each title bar to the middle of the matching edge." : keys
    }

    private var live: Bool { configuration.resizeFeedbackMode == .live }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Give one window more room").font(.title.bold()).accessibilityAddTraits(.isHeader)
            Text("Drag the divider here or select it and use the arrow keys. This example leaves your windows alone.")
            GeometryReader { area in
                let width = max(1, area.size.width)
                let position = width * (preview ?? split)
                let edge = live ? position : width * split
                ZStack(alignment: .leading) {
                    HStack(spacing: 10) {
                        pane("First window", color: .blue).frame(width: max(0, edge - 5))
                        pane("Second window", color: .teal)
                    }
                    if !live, preview != nil {
                        Rectangle().fill(.tint.opacity(0.15)).frame(width: position)
                            .overlay(Rectangle().stroke(.tint, lineWidth: 2))
                    }
                    Image(systemName: "arrow.left.and.right").font(.headline)
                        .frame(width: 36, height: 36).background(.regularMaterial, in: Circle())
                        .frame(width: 48, height: area.size.height)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("practice"))
                            .updating($preview) { value, preview, _ in
                                preview = Self.bounded(split + value.translation.width / width)
                            }
                            .onEnded { commit(split + $0.translation.width / width) })
                        .offset(x: position - 24)
                }
                .coordinateSpace(name: "practice")
            }
            .frame(height: 156)
            .accessibilityRepresentation {
                Slider(value: $split, in: Self.range, step: 0.05) {
                    Text("Practice divider")
                }
                .accessibilityValue("First window \(Int((100 * split).rounded())) percent")
            }
            .focusable()
            .onMoveCommand { direction in
                if direction == .left || direction == .right { commit(split + (direction == .right ? 0.05 : -0.05)) }
            }
            Label(practiced ? "You resized both windows." : live ? "Live Resize changes both windows as you drag." : "Resize Preview shows the new size. Release to resize both windows.",
                  systemImage: practiced ? "checkmark.circle.fill" : "info.circle")
                .font(.callout)
            Divider()
            Text("Try it on a Manual desktop").font(.headline)
            if configuration.linkedResizeEnabled {
                Text("Open two resizable windows on the same desktop. If you chose individual apps, allow both. \(placement) Drag the edge between them and release.")
            } else {
                Text("Linked Resizing is off. Turn it on in Settings ▸ Features to try this with your windows.")
            }
            if configuration.showMenuBarIcon {
                HStack {
                    Image(nsImage: MenuBarIconImage.image(style: .selected(), updateAvailable: false))
                        .renderingMode(.template).accessibilityHidden(true)
                    Text("To practice again, right-click the BetterTile menu bar icon. Choose Setup Assistant…, then Manual and Try Two Windows.")
                }
            } else {
                Text("Reopen BetterTile from Applications. In General, choose Open Setup Assistant…, then Manual and Try Two Windows.")
            }
        }
        .frame(maxWidth: 540)
        .onChange(of: split) { before, after in
            if abs(after - before) > 0.001 { practiced = true }
        }
    }

    private static let range = 0.30...0.70
    private static func bounded(_ value: Double) -> Double { min(range.upperBound, max(range.lowerBound, value)) }

    private func commit(_ value: Double) {
        split = Self.bounded(value)
    }

    private func pane(_ title: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            ForEach([0.9, 0.65, 0.75], id: \.self) { length in
                GeometryReader { bounds in
                    Capsule().fill(color.opacity(0.35)).frame(width: bounds.size.width * length)
                }.frame(height: 6)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct AccessibilityGuide: View {
    static func dragItem() -> NSItemProvider {
        NSItemProvider(object: Bundle.main.bundleURL as NSURL)
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bounce = false
    @State private var hovering = false
    var suppressBounce = false
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 36, weight: .heavy, design: .rounded))
                    .foregroundStyle(.blue)
                    .shadow(color: .white.opacity(0.8), radius: 1)
                    .symbolEffect(.bounce, options: .repeat(3), value: bounce)
                    .frame(width: 44, height: 46)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Turn on \(BetterTileVariant.displayName)").font(.headline)
                    Text("Missing? Drag the app into the list.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Dismiss Guide", systemImage: "xmark.circle.fill", action: dismiss)
                    .labelStyle(.iconOnly).buttonStyle(.plain)
            }
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                Text(BetterTileVariant.displayName).font(.headline)
                Spacer()
                Label("Drag me", systemImage: "hand.draw.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.tint)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 12)
            .background(Color.accentColor.opacity(hovering ? 0.20 : 0.08), in: .rect(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor.opacity(hovering ? 1 : 0.6),
                                  style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onDrag { Self.dragItem() }
        }
        .padding(16)
        .frame(width: 410)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .onAppear { if !reduceMotion && !suppressBounce { bounce = true } }
    }
}

/// Owns the one guided window. Setup and What’s New share it, so a request for
/// one of them replaces the other.
@MainActor final class SetupWindowHolder {
    private(set) var window: NSWindow?
    private var showsWhatsNew = false

    /// Returns the window to bring to the front, and whether it is a new one.
    func open(_ page: SetupPage, model: BetterTileModel,
              delegate: (any NSWindowDelegate)? = nil) -> (window: NSWindow, created: Bool) {
        if page == .whatsNew { SetupAssistantView.markWhatsNewSeen(model: model) }
        if let window {
            if showsWhatsNew == (page == .whatsNew) { return (window, false) }
            // AppKit gives a frame name to one window at a time, and the next one needs it.
            window.setFrameAutosaveName("")
            window.close()
        }
        let view = SetupAssistantView(model: model, initialPage: page,
                                      close: { [weak self] in self?.window?.performClose(nil) })
        let window = view.makeWindow(title: view.windowTitle)
        window.setFrameAutosaveName("BetterTileSetupWindow")
        window.delegate = delegate
        self.window = window
        showsWhatsNew = page == .whatsNew
        return (window, true)
    }

    /// A new request starts at its requested page. Retaining the closed
    /// hosting controller would retain the previous SwiftUI page state.
    func windowWillClose() { window = nil }
}

/// A feature in the setup tour or in What’s New, with a clip or a drawn example.
enum SetupFeature: CaseIterable, Identifiable {
    case snap, resize, wheel, keys, saved, repair
    case switcher, previews, desktopBar, workspaces, focus, glide, presets

    var id: Self { self }

    static let basics: [Self] = [.snap, .resize, .wheel, .keys, .saved, .repair]
    /// The features that came after 0.7.4. Replace them when What’s New changes.
    static let new: [Self] = [.switcher, .previews, .desktopBar, .workspaces, .focus, .glide, .presets]
    /// New users do not need the presets on day one.
    static let tour = basics + new.filter { $0 != .presets }

    var title: String {
        switch self {
        case .snap: "Snap to edges"
        case .resize: "Resize together"
        case .wheel: "Layout Wheel"
        case .keys: "Shortcuts"
        case .saved: "Saved Layouts"
        case .repair: "Repair Layout"
        case .switcher: "Window Switcher"
        case .previews: "Window Previews"
        case .desktopBar: "Desktop Bar"
        case .workspaces: "Workspaces"
        case .focus: "Focus effects"
        case .glide: "Glide"
        case .presets: "Wheel presets"
        }
    }

    var summary: String {
        switch self {
        case .snap: "Put a window on one side"
        case .resize: "Resize two windows at once"
        case .wheel: "Choose a position with your pointer"
        case .keys: "Move a window with the keyboard"
        case .saved: "Bring back an arrangement"
        case .repair: "Tidy up your desktop"
        case .switcher: "Go straight to one window"
        case .previews: "See an app’s windows from the Dock"
        case .desktopBar: "Keep your desktops in view"
        case .workspaces: "Restore your saved setup"
        case .focus: "See which window you are in"
        case .glide: "Watch windows slide into place"
        case .presets: "Keep more than one wheel"
        }
    }

    var tryIt: String {
        switch self {
        case .snap: "Drag a window by its title bar to the middle of the left screen edge. Let go when you see the preview."
        case .resize: "In Manual, snap two windows side by side. Drag their shared edge. With Resize Preview, release to resize both or press Escape to cancel."
        case .wheel: "Hold Control, Option and Shift. The wheel opens at the pointer. Move toward a position and release."
        case .keys: "With the default shortcuts, Control–Option–Left Arrow moves the front window to the left half. Control–Option–Return fills the screen."
        case .saved: "Choose Save Current Layout in Settings ▸ Saved Layouts. Apply it later from the menu bar. Undo Apply can reverse a display move. Apps stay open and windows brought from another desktop can stay here."
        case .repair: "Choose Repair Layout in the BetterTile menu to rebuild the layout. In Manual with several eligible windows, this switches the desktop to Adaptive."
        case .switcher: "Choose Option-Tab or Command-Tab. Tap it to switch back, or hold the first key to see every window."
        case .previews: "Point to an app in the Dock and choose one of its windows. Window pictures are optional and need Screen Recording."
        case .desktopBar: "Your desktops sit beside the Dock or at a screen edge. Point to one to see its windows. Click one to go there."
        case .workspaces: "Choose Save Current Setup in Settings ▸ Workspaces. Restore Setup reopens available apps. Each app chooses its documents. After a restart, desktops match by position on each display. Escape or Cancel stops Restore and keeps completed moves."
        case .focus: "A short halo marks the window after a shortcut, a menu command or a switch. You can add a border or dim the other windows."
        case .glide: "Choose Glide in Settings ▸ Window Layout. It needs Screen Recording. Without it, windows move instantly."
        case .presets: "Each preset is its own Layout Wheel with its own commands. Choose, change or add one in Settings ▸ Layout Wheel."
        }
    }

    var symbol: String {
        switch self {
        case .snap: "rectangle.lefthalf.filled"
        case .resize: "arrow.left.and.right"
        case .wheel: "circle.circle"
        case .keys: "keyboard"
        case .saved: "bookmark"
        case .repair: "wrench.adjustable"
        case .switcher: "macwindow.and.cursorarrow"
        case .previews: "photo.on.rectangle"
        case .desktopBar: "dock.rectangle"
        case .workspaces: "rectangle.3.group"
        case .focus: "rays"
        case .glide: "wind"
        case .presets: "circle.grid.2x1"
        }
    }

    var tint: Color {
        switch self {
        case .snap, .switcher: .blue
        case .resize, .desktopBar: .teal
        case .wheel, .workspaces, .presets: .purple
        case .keys: .gray
        case .saved: .indigo
        case .repair: .green
        case .previews: .pink
        case .focus: .orange
        case .glide: .mint
        }
    }

    /// The features without a recording draw their own example.
    var clip: SetupClip? {
        switch self {
        case .snap: .snap
        case .resize: .resize
        case .wheel: .wheel
        case .keys: .keys
        case .saved: .saved
        case .repair: .repair
        case .switcher, .previews, .desktopBar, .workspaces, .focus, .glide, .presets: nil
        }
    }

    /// These start off. The last Setup step has their switches.
    var isChosenInSwitching: Bool { self == .switcher || self == .previews || self == .desktopBar }

    /// The switch on the Features page that turns this feature on.
    var appFeature: AppFeature? {
        switch self {
        case .switcher: .windowSwitcher
        case .previews: .dockWindowPreviews
        case .desktopBar: .desktopBar
        case .focus: .focusEffects
        default: nil
        }
    }

    var settingsPage: SettingsDestination {
        switch self {
        case .snap: .snapZones
        case .resize, .repair, .focus, .glide: .windowLayout
        case .wheel, .presets: .layoutWheel
        case .keys: .shortcuts
        case .saved: .savedLayouts
        case .switcher: .windowSwitcher
        case .previews: .windowPreviews
        case .desktopBar: .desktopBar
        case .workspaces: .workspaces
        }
    }

    func next(in items: [Self]) -> Self? { items.drop(while: { $0 != self }).dropFirst().first }
    func previous(in items: [Self]) -> Self? { items.prefix(while: { $0 != self }).last }
}

private extension LayoutMode {
    var setupHeading: String {
        switch self {
        case .manual, .linked: "Place windows yourself"
        case .bento: "Keep windows side by side"
        case .tabbed: "Switch windows with tabs"
        }
    }

    var setupDescription: String {
        switch self {
        case .manual, .linked: "Drag a window to a screen edge to snap it into place. Other windows stay where you put them."
        case .bento: "BetterTile arranges up to six windows. Open another window and the others make room."
        case .tabbed: "BetterTile groups windows into one pane. Click a tab to switch windows. Turn off Stage Manager first."
        }
    }

    var setupClip: SetupClip {
        switch self {
        case .manual, .linked: .snap
        case .bento: .adaptive
        case .tabbed: .tabbed
        }
    }
}
