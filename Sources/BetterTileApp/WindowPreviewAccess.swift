// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import Observation
import SwiftUI

/// The local preference and the macOS grant are independent. Neither grants the other.
@MainActor @Observable final class WindowPreviewAccess {
    private static let key = "BetterTileWindowThumbnails"
    private static let otherDesktopsKey = "BetterTileOtherDesktopPictures"
    private(set) var requested: Bool
    private(set) var includeOtherDesktops: Bool
    private(set) var systemGrant: Bool?
    private var allowed: Bool { systemGrant == true }
    var status: String {
        guard let systemGrant else { return "Checking…" }
        if systemGrant { return "Granted" }
        return requested ? "Waiting" : "Not granted"
    }
    func detail(motion: WindowMotionMode) -> String {
        if motion == .spring {
            return enabled ? "Previews on · Glide selected" : "For previews and Glide."
        }
        if enabled { return "Window previews are on." }
        if requested { return "Allow access for window previews." }
        if systemGrant == true { return "Window previews are off." }
        return "Optional for window previews."
    }
    var enabled: Bool { requested && allowed }
    private let defaults: UserDefaults?
    private let preflight: () -> Bool
    private let request: () -> Bool
    private let captureCheck: @MainActor () async -> Bool
    @ObservationIgnored private var authorizationRevision: UInt = 0
    private let panels = NSHashTable<WindowThumbnails>.weakObjects()
    @ObservationIgnored var invalidate: () -> Void = {}

    init(defaults: UserDefaults? = nil, preflight: @escaping () -> Bool = { false },
         request: @escaping () -> Bool = { false },
         captureCheck: (@MainActor () async -> Bool)? = nil) {
        self.defaults = defaults
        self.preflight = preflight
        self.request = request
        self.captureCheck = captureCheck ?? { preflight() }
        let previousRequest = defaults?.bool(forKey: Self.key) == true
        requested = previousRequest
        // The earlier permission explanation covered pictures on current
        // desktops only. Preserve that scope until the user opts in.
        includeOtherDesktops = defaults?.object(forKey: Self.otherDesktopsKey) as? Bool ?? !previousRequest
    }

    static func live() -> WindowPreviewAccess {
        .init(defaults: .standard, preflight: WindowThumbnailProvider.preflight,
              request: WindowThumbnailProvider.requestAccess,
              captureCheck: { await WindowThumbnailProvider.preflightForCapture() })
    }

    /// Called only by the permission button, after explaining what the user will see.
    func enable() {
        authorizationRevision &+= 1
        requested = true
        defaults?.set(includeOtherDesktops, forKey: Self.otherDesktopsKey)
        defaults?.set(true, forKey: Self.key)
        if !preflight() { _ = request() }
        refresh()
    }

    func disable() {
        // An earlier request can be the only record of current-desktop
        // consent. Keep that limit before removing the request.
        if requested, !includeOtherDesktops {
            defaults?.set(false, forKey: Self.otherDesktopsKey)
        }
        requested = false
        defaults?.removeObject(forKey: Self.key)
        clearPreviews()
    }

    func setOtherDesktops(_ include: Bool) {
        guard includeOtherDesktops != include else { return }
        includeOtherDesktops = include
        defaults?.set(include, forKey: Self.otherDesktopsKey)
        if !include {
            for panel in panels.allObjects { panel.removeOtherDesktopPictures() }
        }
    }

    func track(_ panel: WindowThumbnails) {
        panels.add(panel)
    }

    private func clearPreviews() {
        authorizationRevision &+= 1
        guard !panels.allObjects.isEmpty || allowed else { return }
        // A retiring panel can still own pictures when another one opens.
        for panel in panels.allObjects { panel.close() }
        panels.removeAllObjects()
        invalidate()
    }

    @discardableResult func refresh() -> Bool {
        guard requested else { return false }
        return update(preflight())
    }

    /// A status display can check the system permission without enabling
    /// pictures, enumerating windows or showing a prompt.
    func checkStatus() async {
        let revision = authorizationRevision
        let granted = await captureCheck()
        guard !Task.isCancelled, revision == authorizationRevision else { return }
        _ = update(granted)
    }

    /// An old positive result cannot undo a denial or a local opt-out.
    func refreshForCapture() async -> Bool {
        guard requested, !Task.isCancelled else { return false }
        let revision = authorizationRevision
        let granted = await captureCheck()
        guard !Task.isCancelled, requested, authorizationRevision == revision else { return false }
        return update(granted)
    }

    private func update(_ granted: Bool) -> Bool {
        if !granted { clearPreviews() }
        if systemGrant != granted { systemGrant = granted }
        return enabled
    }
}

/// Settings can show the system grant even if the local preview switch
/// is off. Recheck when coming back from System Settings, without polling.
private struct PreviewPermissionStatus: ViewModifier {
    let access: WindowPreviewAccess
    @State private var revision = 0

    func body(content: Content) -> some View {
        content
            .task(id: revision) { await access.checkStatus() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                revision &+= 1
            }
    }
}

extension View {
    func previewPermissionStatus(_ access: WindowPreviewAccess) -> some View {
        modifier(PreviewPermissionStatus(access: access))
    }
}

struct WindowPreviewControls: View {
    let access: WindowPreviewAccess
    var inSettings = false

    private var reason: String {
        let scope = access.includeOtherDesktops ? " It covers other desktops when you include their windows." : ""
        return "Screen Recording shows window pictures on current desktops.\(scope) They stay in memory only while you switch or browse. "
            + "BetterTile saves no pictures and records no audio or video. Glide uses the same access for "
            + "moving windows, wallpaper and visible app content in the motion area. "
            + "Choose Instant in Window Layout to turn Glide off."
    }
    private var waiting: String {
        "In Privacy & Security → Screen & System Audio Recording, turn on \(BetterTileVariant.displayName). Reopen the app if asked. Until then, icons and titles still work."
    }

    var body: some View {
        Group {
            if inSettings {
                VStack(spacing: 0) {
                    SettingsRow("Screen Recording · \(access.status)", searchTitle: "Screen Recording", caption: reason) { action }
                    if access.requested && !access.enabled {
                        SettingsSeparator()
                        SettingsRow("Waiting for access", caption: waiting) { retry }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Use icons and titles, or add pictures to Window Switcher and Dock previews.")
                    Text(reason).foregroundStyle(.primary.opacity(0.86))
                    if access.enabled {
                        Label("Window previews are on", systemImage: "checkmark.circle.fill").fontWeight(.medium)
                    } else if access.requested {
                        Label("Waiting for access", systemImage: "lock.fill").fontWeight(.medium)
                        Text(waiting).foregroundStyle(.primary.opacity(0.86))
                    }
                    action
                    if access.requested && !access.enabled { retry }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .previewPermissionStatus(access)
    }

    @ViewBuilder private var action: some View {
        if access.enabled {
            Button("Turn Off Previews") { access.disable() }
                .modifier(PreviewButtonStyle())
                .help("Clear previews now. Manage Screen Recording access separately in System Settings.")
        } else if access.requested {
            Button("Open System Settings…", systemImage: "arrow.up.forward.app") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            }
            .modifier(PreviewButtonStyle(prominent: true))
        } else {
            Button("Enable Window Previews…", systemImage: "macwindow") { access.enable() }
                .modifier(PreviewButtonStyle(prominent: true))
        }
    }

    private var retry: some View {
        HStack {
            Button("Check Again") { access.refresh() }
            Button("Use Icons Only") { access.disable() }
        }
        .modifier(PreviewButtonStyle())
    }
}

private struct PreviewButtonStyle: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    var prominent = false

    @ViewBuilder func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased {
            if prominent { content.buttonStyle(.borderedProminent) }
            else { content.buttonStyle(.bordered) }
        } else {
            if prominent { content.buttonStyle(.glassProminent) }
            else { content.buttonStyle(.glass) }
        }
    }
}

/// The sample uses only drawn content, even when previews are enabled.
struct WindowPreviewExample: View {
    var axis = DockWindowPreviewLayout.Axis.horizontal
    var icon: NSImage?
    var style = DockWindowPreviewLayout.Style.regular
    var finish = DesktopBarFinish.clear
    var appearance = OverlayAppearance()

    var body: some View {
        let stack = axis == .horizontal ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 10))
        stack {
            picture("Field guide", symbol: "mountain.2.fill", color: .indigo)
            picture("Trip planner", symbol: "map.fill", color: .teal)
        }
        .padding(7)
        .dockGlass(appearance, radius: 18, finish: finish)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Two sample Safari windows, " + (axis == .horizontal ? "side by side" : "stacked")
            + (style == .regular ? ", with app labels" : ", without labels"))
    }

    private func picture(_ title: String, symbol: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.title)
                Text(title).font(.caption.weight(.medium))
            }
            .foregroundStyle(.white)
            .frame(width: axis == .horizontal ? 110 : 168, height: axis == .horizontal ? 72 : 86)
            .background(color.gradient, in: .rect(cornerRadius: 11))
            if style == .regular {
                HStack(spacing: 4) {
                    if let icon {
                        Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                    }
                    Text("Safari").font(.caption.weight(.semibold))
                }
                .padding(.leading, 3)
            }
        }
    }
}
