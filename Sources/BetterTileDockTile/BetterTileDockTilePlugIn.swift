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
@objc(BetterTileDockTilePlugIn)
@MainActor
final class BetterTileDockTilePlugIn: NSObject, @preconcurrency NSDockTilePlugIn {
    private var dockTile: NSDockTile?
    private var app: Bundle?
    private var observer: NSObjectProtocol?

    func setDockTile(_ dockTile: NSDockTile?) {
        if let observer {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        observer = nil
        self.dockTile = dockTile
        app = Self.appBundle()
        guard dockTile != nil, let identifier = app?.bundleIdentifier else { return }
        redraw()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: AppIconStyle.changedNotificationName(bundleIdentifier: identifier), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.redraw() }
        }
    }

    /// The app that contains this plug-in: BetterTile.app/Contents/PlugIns/<plug-in>.
    private static func appBundle() -> Bundle? {
        let url = Bundle(for: BetterTileDockTilePlugIn.self).bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return url.pathExtension == "app" ? Bundle(url: url) : nil
    }

    private func redraw() {
        guard let dockTile, let app, let identifier = app.bundleIdentifier else { return }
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
