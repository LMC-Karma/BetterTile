// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("See snapshots in Window Switcher and Desktop Bar, or use icons and titles.")
            Text("macOS requires Screen Recording for snapshots. They stay in memory while you browse. BetterTile never saves or shares them or records video or audio.")
                .foregroundStyle(.primary.opacity(0.86))
            if access.enabled {
                Label("Window previews are on", systemImage: "checkmark.circle.fill")
                    .fontWeight(.medium)
                Button("Turn Off Previews") { access.disable() }
                    .modifier(PreviewButtonStyle())
                    .help("Clear previews now. Manage Screen Recording access separately in System Settings.")
            } else if access.requested {
                Label("Waiting for access", systemImage: "lock.fill")
                    .fontWeight(.medium)
                Text("In Privacy & Security → Screen & System Audio Recording, turn on \(BetterTileVariant.displayName). Reopen the app if asked. Until then, icons and titles still work.")
                    .foregroundStyle(.primary.opacity(0.86))
                Button("Open System Settings…", systemImage: "arrow.up.forward.app") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .modifier(PreviewButtonStyle(prominent: true))
                HStack {
                    Button("Check Again") { access.refresh() }
                    Button("Use Icons Only") { access.disable() }
                }
                .modifier(PreviewButtonStyle())
            } else {
                Button("Enable Window Previews…", systemImage: "macwindow") { access.enable() }
                    .modifier(PreviewButtonStyle(prominent: true))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { access.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            access.refresh()
        }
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 0) {
                row("Field guide", app: "Safari") {
                    ZStack {
                        Rectangle().fill(Color.indigo.gradient)
                        Image(systemName: "mountain.2.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(.white)
                    }
                }
                Divider().padding(.leading, 96)
                row("Project notes", app: "Notes") {
                    HStack(spacing: 6) {
                        Color.yellow.frame(width: 17)
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach([34, 43, 26], id: \.self) { width in
                                Capsule().fill(.black.opacity(0.55)).frame(width: CGFloat(width), height: 3)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .background(.white)
                }
            }
            .padding(8)
            .frame(width: 230)
            .modifier(ExampleSurface(opaque: reduceTransparency || contrast == .increased))
            Text("Sample windows").font(.caption).foregroundStyle(.primary.opacity(0.86))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sample window previews for Safari and Notes")
    }

    private func row(_ title: String, app: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 12) {
            VStack(spacing: 0) {
                HStack(spacing: 3) {
                    ForEach(0..<3) { _ in Circle().frame(width: 4, height: 4) }
                    Spacer()
                }
                .foregroundStyle(.primary.opacity(0.86))
                .padding(4)
                .background(Color(nsColor: .windowBackgroundColor))
                content()
            }
            .frame(width: 76, height: 50)
            .clipShape(.rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.primary.opacity(0.2)))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(app).font(.caption).foregroundStyle(.primary.opacity(0.86))
            }
            Spacer(minLength: 0)
        }
        .padding(8)
    }

    private struct ExampleSurface: ViewModifier {
        let opaque: Bool

        @ViewBuilder func body(content: Content) -> some View {
            let shape = RoundedRectangle(cornerRadius: 20)
            if opaque {
                content.background(Color(nsColor: .windowBackgroundColor), in: shape)
                    .overlay(shape.strokeBorder(.secondary))
            } else {
                content.glassEffect(.regular, in: shape)
            }
        }
    }
}
