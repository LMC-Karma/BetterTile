// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit

/// Draws the chosen App icon on BetterTile's Dock tile while BetterTile is not running.
///
/// macOS keeps the picture of a pinned Dock tile that it read when the Dock started. It ignores
/// later Finder icon changes, so without this plug-in a pinned tile shows an old icon after each
/// quit until the next login. The Dock loads this public `NSDockTilePlugIn` in its own helper
/// process. The plug-in reads one preference of the app and one image from the app bundle. It
/// writes nothing, opens no network connection, and needs no permission.
///
/// Debug and Release use different Objective-C class names, so one Dock helper can load both.
#if DEBUG
@objc(BetterTileDebugDockTilePlugIn)
#else
@objc(BetterTileDockTilePlugIn)
#endif
final class BetterTileDockTilePlugIn: NSObject, NSDockTilePlugIn, @unchecked Sendable {
    // Main queue only. The entry point moves every call there before it touches this state.
    @MainActor private var refresh: DockTileRefresh?

    nonisolated func setDockTile(_ dockTile: NSDockTile?) {
        nonisolated(unsafe) let dockTile = dockTile
        DockTileRefresh.onMainQueue { [self] in
            attach(dockTile)
        }
    }

    @MainActor private func attach(_ dockTile: NSDockTile?) {
        refresh?.stop()
        refresh = nil
        guard let dockTile, let app = Self.appBundle(), let identifier = app.bundleIdentifier else { return }
        let refresh = DockTileRefresh { Self.draw(on: dockTile, app: app, identifier: identifier) }
        self.refresh = refresh
        refresh.follow(bundleIdentifier: identifier)
    }

    /// The app that contains this plug-in: BetterTile.app/Contents/PlugIns/<plug-in>.
    private static func appBundle() -> Bundle? {
        let url = Bundle(for: BetterTileDockTilePlugIn.self).bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return url.pathExtension == "app" ? Bundle(url: url) : nil
    }

    @MainActor private static func draw(on dockTile: NSDockTile, app: Bundle, identifier: String) {
        CFPreferencesAppSynchronize(identifier as CFString)
        let stored = CFPreferencesCopyAppValue(AppIconStyle.defaultsKey as CFString, identifier as CFString) as? String
        if let name = AppIconStyle.dockTileResourceName(storedValue: stored), let image = app.image(forResource: name) {
            let view = NSImageView(image: image)
            view.imageScaling = .scaleProportionallyUpOrDown
            dockTile.contentView = view
        } else {
            // No saved choice, or a missing picture: the Dock shows the app bundle's icon.
            dockTile.contentView = nil
        }
        dockTile.display()
    }
}
