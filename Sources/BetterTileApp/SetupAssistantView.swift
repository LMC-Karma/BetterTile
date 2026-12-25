// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

enum SetupPage: String {
    case welcome, accessibility, mode, features, previews

    init?(diagnosticName: String) {
        let name = diagnosticName.lowercased()
        self.init(rawValue: name == "compatibility" ? "mode" : name)
    }

    @MainActor static func atLaunch(completionVersion: Int, granted: Bool) -> Self? {
        if completionVersion < SetupAssistantView.currentVersion { return .welcome }
        return granted ? nil : .accessibility
    }

    func afterPermissionChange(granted: Bool) -> Self {
        if granted && self == .accessibility { return .mode }
        if !granted && (self == .mode || self == .previews) { return .accessibility }
        return self
    }
}

struct SetupAssistantView: View {
    static let currentVersion = 1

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
        close = previewClose
    }
#endif
    @State private var page: SetupPage
    @State private var startingMode: LayoutMode
    @State private var feature: SetupFeature = .snap
    @State private var switchingPage = SwitchingPage.previews
    @State private var showCompatibility = false
    @State private var guideRequested = false
    @State private var guide: NSPanel?
    let close: () -> Void

    init(model: BetterTileModel, initialPage: SetupPage, close: @escaping () -> Void) {
        self.model = model
        _page = State(initialValue: initialPage)
        _startingMode = State(initialValue: model.configuration.defaultLayoutMode.availableMode)
        self.close = close
    }

    var body: some View {
        VStack(spacing: 0) {
#if DEBUG
            if model == nil { previewControls }
#endif
            HStack {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32)
                Text("BetterTile Setup").font(.headline)
                Spacer()
                if waiting && !granted {
                    ProgressView().controlSize(.small)
                    Text("Checking for access…")
                } else {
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
                    case .features: tour
                    case .previews: previewPermission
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
            Button("Welcome") { page = .welcome }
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

    private var tour: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Things to try").font(.headline)
                ForEach(SetupFeature.allCases) { item in
                    choice(item.title, selected: feature == item, action: { feature = item }) {
                        Image(systemName: item.symbol)
                            .foregroundStyle(feature == item ? Color.white : item.tint)
                            .frame(width: 22, height: 22)
                    }
                }
            }
            .frame(width: 196)
            VStack(alignment: .leading, spacing: 10) {
                SetupClipView(clip: feature.clip).id(feature)
                Text(feature.summary).font(.title2.bold())
                Text(feature.tryIt)
                Menu("Help and Feedback") {
                    Link("Website", destination: URL(string: "https://lmc-karma.github.io/BetterTile/")!)
                    Link("Report a Bug", destination: URL(string: "https://github.com/LMC-Karma/BetterTile/issues/new?template=bug.yml")!)
                    Link("Suggest an Improvement", destination: URL(string: "https://github.com/LMC-Karma/BetterTile/issues/new?template=feature.yml")!)
                }
                .fixedSize()
            }
        }
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void,
                        @ViewBuilder icon: () -> some View) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                icon()
                Text(title)
                Spacer(minLength: 0)
            }
            .padding(10)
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
        HStack(spacing: 10) {
            switch page {
            case .previews:
                Button("Back to Modes") { page = .mode }
            case .features:
                if let previous = feature.previous {
                    Button("Back") { feature = previous }
                } else {
                    Button(granted ? "Back to Modes" : "Back") { page = granted ? .mode : .welcome }
                }
                if feature.next != nil {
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
                if page == .features, let next = feature.next {
                    Button("Next") { feature = next }
                } else if !granted {
                    accessButton
                } else if page == .welcome {
                    Button("Choose Starting Mode") { page = .mode }
                } else if page != .previews {
                    Button("Continue") { page = .previews }
                } else {
                    Button("Start in \(startingMode.title)") {
                        guard let model else { close(); return }
                        Self.finish(model: model, mode: startingMode, close: close)
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }

    private var steps: some View {
        let current = !granted ? 0 : page == .previews ? 2 : 1
        return HStack(spacing: 16) {
            ForEach(Array(["Access", "Starting mode", "Switching"].enumerated()), id: \.offset) { index, title in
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

/// A feature on the Setup Assistant's last page, with the clip that shows it.
enum SetupFeature: CaseIterable, Identifiable {
    case snap, resize, wheel, keys, saved, repair

    var id: Self { self }

    var title: String {
        switch self {
        case .snap: "Snap to edges"
        case .resize: "Resize together"
        case .wheel: "Layout Wheel"
        case .keys: "Shortcuts"
        case .saved: "Saved Layouts"
        case .repair: "Repair Layout"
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
        }
    }

    var tryIt: String {
        switch self {
        case .snap: "Drag a window by its title bar to the left edge of your screen. Let go when you see the preview."
        case .resize: "Snap two windows side by side. Drag the edge between them to give one window more room."
        case .wheel: "Hold Control, Option and Shift. The wheel opens at the pointer. Move toward a position and release."
        case .keys: "Press Control-Option-Left Arrow to move the front window to the left half. Control-Option-Return fills the screen."
        case .saved: "Arrange a few windows, then choose Save Current Layout in Settings ▸ Saved Layouts. Apply it later from the menu bar."
        case .repair: "If windows overlap or leave gaps, click BetterTile in the menu bar and choose Repair Layout."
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
        }
    }

    var tint: Color {
        switch self {
        case .snap: .blue
        case .resize: .teal
        case .wheel: .purple
        case .keys: .gray
        case .saved: .indigo
        case .repair: .green
        }
    }

    var clip: SetupClip {
        switch self {
        case .snap: .snap
        case .resize: .resize
        case .wheel: .wheel
        case .keys: .keys
        case .saved: .saved
        case .repair: .repair
        }
    }
}

extension SetupFeature {
    var next: Self? { Self.allCases.drop(while: { $0 != self }).dropFirst().first }
    var previous: Self? { Self.allCases.prefix(while: { $0 != self }).last }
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
