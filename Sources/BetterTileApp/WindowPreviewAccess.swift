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
    private(set) var requested: Bool
    private(set) var allowed = false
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
        requested = defaults?.bool(forKey: Self.key) == true
    }

    static func live() -> WindowPreviewAccess {
        .init(defaults: .standard, preflight: WindowThumbnailProvider.preflight,
              request: WindowThumbnailProvider.requestAccess,
              captureCheck: { await WindowThumbnailProvider.preflightForCapture() })
    }

    /// Called only by the permission button, after explaining what the user will see.
    func enable() {
        requested = true
        defaults?.set(true, forKey: Self.key)
        if !preflight() { _ = request() }
        refresh()
    }

    func disable() {
        requested = false
        defaults?.removeObject(forKey: Self.key)
        clearPreviews()
    }

    func track(_ panel: WindowThumbnails) {
        panels.add(panel)
    }

    private func clearPreviews() {
        authorizationRevision &+= 1
        guard allowed || !panels.allObjects.isEmpty else { return }
        allowed = false
        // A retiring panel can still own pictures when another one opens.
        for panel in panels.allObjects { panel.close() }
        panels.removeAllObjects()
        invalidate()
    }

    @discardableResult func refresh() -> Bool {
        update(requested && preflight())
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
        if granted { allowed = true }
        else { clearPreviews() }
        return enabled
    }
}

struct WindowPreviewControls: View {
    let access: WindowPreviewAccess
    var inSettings = false

    private let reason = "Screen Recording lets BetterTile show pictures in Window Switcher and Dock previews. Pictures stay in memory only while you browse. BetterTile never saves or shares them or records video or audio."
    private var waiting: String {
        "In Privacy & Security → Screen & System Audio Recording, turn on \(BetterTileVariant.displayName). Reopen the app if asked. Until then, icons and titles still work."
    }

    var body: some View {
        Group {
            if inSettings {
                VStack(spacing: 0) {
                    SettingsRow(access.enabled ? "Window previews are on" : "Screen Recording",
                                caption: reason) { action }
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
        .onAppear { access.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            access.refresh()
        }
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

    var body: some View {
        let stack = axis == .horizontal ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 10))
        stack {
            picture("Field guide", symbol: "mountain.2.fill", color: .indigo)
            picture("Trip planner", symbol: "map.fill", color: .teal)
        }
        .padding(7)
        .workspaceGlass(radius: 18)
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
