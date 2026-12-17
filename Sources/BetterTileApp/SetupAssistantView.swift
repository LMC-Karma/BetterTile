// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

enum SetupPage: String {
    case welcome, accessibility, mode, features

    init?(diagnosticName: String) {
        let name = diagnosticName.lowercased()
        self.init(rawValue: name == "compatibility" ? "mode" : name)
    }

    func afterPermissionChange(granted: Bool) -> Self {
        if granted && self == .accessibility { return .mode }
        if !granted && self == .mode { return .accessibility }
        return self
    }
}

struct SetupAssistantView: View {
    static let currentVersion = 1

    @Bindable var model: BetterTileModel
    @State private var page: SetupPage
    @State private var startingMode: LayoutMode
    @State private var feature: SetupFeature = .snap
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
            HStack {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32)
                Text("BetterTile Setup").font(.headline)
                Spacer()
                if model.hasAccessibilityPermission {
                    Label("Accessibility on", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else if model.isWaitingForAccessibilityPermission {
                    ProgressView().controlSize(.small)
                    Text("Checking for access…")
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            Divider()
            ScrollView {
                Group {
                    switch page {
                    case .welcome: welcome
                    case .accessibility: accessibilityPage
                    case .mode: modes
                    case .features: tour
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
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: model.hasAccessibilityPermission, initial: true) {
            if model.hasAccessibilityPermission { dismissGuide() }
            page = page.afterPermissionChange(granted: model.hasAccessibilityPermission)
        }
        .onChange(of: model.isWaitingForAccessibilityPermission) {
            if !model.isWaitingForAccessibilityPermission { dismissGuide() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)) { _ in
            updateGuide()
        }
        .onDisappear { dismissGuide() }
    }

    private var welcome: some View {
        HStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Welcome to BetterTile").font(.largeTitle.bold())
                Text("Snap windows side by side, then drag the edge between them to resize both.")
                if !model.hasAccessibilityPermission {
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
            .foregroundStyle(.secondary)
    }

    private var accessibilityPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Turn on BetterTile in Accessibility").font(.largeTitle.bold())
            permissionExplanation
            Text("In System Settings, open Privacy & Security → Accessibility. Turn on BetterTile and confirm if macOS asks.")
            Text("If BetterTile is missing, drag the app from the guide into the list, or click + and choose BetterTile in Applications.")
            HStack {
                Button("Request Access…") { model.requestAccessibilityPermission() }
                Button("Check Again") { model.recheckAccessibilityPermission() }
            }
            Text("When access is on, return to BetterTile to choose a starting mode.").foregroundStyle(.secondary)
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
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 8)
            }
            .frame(width: 180)
            VStack(alignment: .leading, spacing: 10) {
                SetupClipView(clip: startingMode.setupClip).id(startingMode)
                Text(startingMode.setupHeading).font(.title2.bold())
                Text(startingMode.setupDescription)
                Text(startingMode == model.configuration.defaultLayoutMode.availableMode
                     ? "Your current layout stays as it is."
                     : "This changes desktops that use your current default mode.")
                    .fontWeight(.medium)
                DisclosureGroup("Already use macOS tiling?", isExpanded: $showCompatibility) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Window → Move & Resize still works. If you prefer macOS for edge drags, turn off Drag Snapping in BetterTile Settings → General.")
                        Text("With Stage Manager on, dragging a group moves only one window. Turn Stage Manager off to use Tabbed.")
                        Button("Open Desktop & Dock Settings") { openDesktopAndDockSettings() }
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

    private var navigation: some View {
        HStack(spacing: 10) {
            if page == .features {
                Button(model.hasAccessibilityPermission ? "Back to Modes" : "Back") {
                    page = model.hasAccessibilityPermission ? .mode : .welcome
                }
                if let next = feature.next {
                    Button("Next") { feature = next }
                }
            } else {
                Button("Set Up Later", action: close).keyboardShortcut(.cancelAction)
                Button(page == .mode ? "Take a Quick Tour" : "Preview Features") {
                    dismissGuide()
                    feature = .snap
                    page = .features
                }
            }
            Spacer()
            Group {
                if !model.hasAccessibilityPermission {
                    Button("Open Accessibility Settings") {
                        page = .accessibility
                        guideRequested = true
                        model.openAccessibilitySettings()
                        updateGuide()
                    }
                } else if page == .welcome {
                    Button("Choose Starting Mode") { page = .mode }
                } else {
                    Button(page == .features && feature.next != nil
                           ? "Skip Tour and Start in \(startingMode.title)" : "Start in \(startingMode.title)") {
                        Self.finish(model: model, mode: startingMode, close: close)
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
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

private struct AccessibilityGuide: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title).foregroundStyle(.blue)
                    .symbolEffect(.bounce, options: .repeat(3), value: bounce)
                    .accessibilityHidden(true)
                Text("Turn on BetterTile in Accessibility").font(.headline)
                Spacer()
                Button("Dismiss Guide", systemImage: "xmark.circle.fill", action: dismiss)
                    .labelStyle(.iconOnly).buttonStyle(.plain)
            }
            HStack {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38)
                Text("Missing from the list? Drag BetterTile there.")
                Spacer()
                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
            }
            .padding(8)
            .background(.quaternary, in: .rect(cornerRadius: 12))
            .contentShape(Rectangle())
            .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
        }
        .padding(16)
        .frame(width: 410)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .onAppear { if !reduceMotion { bounce = true } }
    }

    @State private var bounce = false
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
