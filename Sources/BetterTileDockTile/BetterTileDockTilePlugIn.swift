// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit

/// Draws the chosen App icon on BetterTile's pinned Dock tile while BetterTile is not running,
/// and also while it runs with Show Dock icon off.
///
/// A pinned Dock tile can keep showing a cached icon after the Finder icon changes. The Dock
/// loads this plug-in in a helper process through AppKit's public `NSDockTilePlugIn` extension
/// point. The plug-in reads the app's bundle identifier, one preference of the app, and the
/// matching image from the app bundle. It sets no preferences, opens no network connection, and
/// needs no permission.
///
/// The Dock can host several apps' plug-ins in one helper process, so this class keeps little
/// state. A source test and a release binary check look for known trap patterns. If there is no
/// saved choice, or the plug-in cannot identify the app or load the image, it sets
/// `contentView = nil` so the Dock supplies the icon. The class declares no `dockTile` property: its setter would be `setDockTile:`, the
/// entry point itself.
///
/// Debug and Release use different Objective-C class names, so one Dock helper can load both.
#if DEBUG
@objc(BetterTileDebugDockTilePlugIn)
#else
@objc(BetterTileDockTilePlugIn)
#endif
final class BetterTileDockTilePlugIn: NSObject, NSDockTilePlugIn, @unchecked Sendable {
    // Main queue only. The entry point moves every call there before it touches this state.
    @MainActor private var tile: NSDockTile?
    @MainActor private var refresh: DockTileRefresh?

    nonisolated func setDockTile(_ dockTile: NSDockTile?) {
        nonisolated(unsafe) let dockTile = dockTile
        DockTileRefresh.onMainQueue { [self] in
            attach(dockTile)
        }
    }

    @MainActor private func attach(_ dockTile: NSDockTile?) {
        // The same tile again already follows the choice. Doing nothing also means that no call
        // from the Dock can start a loop of redraws.
        if let dockTile, dockTile === tile { return }
        refresh?.stop()
        refresh = nil
        tile = dockTile
        guard let dockTile else { return }
        guard let app = Self.appURL(), let identifier = Bundle(url: app)?.bundleIdentifier else {
            Self.show(nil, on: dockTile, app: nil)
            return
        }
        // This object keeps the app's location and identifier, not a bundle or an image. Foundation
        // still caches the `Bundle(url:)` object for the life of the helper process. The image
        // loads only when the choice changes.
        let refresh = DockTileRefresh(
            read: { Self.savedResourceName(identifier: identifier) },
            show: { Self.show($0, on: dockTile, app: app) }
        )
        self.refresh = refresh
        refresh.follow(bundleIdentifier: identifier)
    }

    /// The app that contains this plug-in: BetterTile.app/Contents/PlugIns/<plug-in>.
    private static func appURL() -> URL? {
        let url = Bundle(for: BetterTileDockTilePlugIn.self).bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return url.pathExtension == "app" ? url : nil
    }

    private static func savedResourceName(identifier: String) -> String? {
        CFPreferencesAppSynchronize(identifier as CFString)
        let stored = CFPreferencesCopyAppValue(AppIconStyle.defaultsKey as CFString, identifier as CFString) as? String
        return AppIconStyle.dockTileResourceName(storedValue: stored)
    }

    /// Returns true when the tile shows what was asked: the picture, or the Dock's own icon for nil.
    /// False when the picture could not be loaded, so that the next change notification tries again.
    @MainActor @discardableResult
    private static func show(_ name: String?, on dockTile: NSDockTile, app: URL?) -> Bool {
        var drawn = name == nil
        if let name, let app, let image = Bundle(url: app)?.image(forResource: name) {
            // A view the size of the tile, not of the image. It replaces, and so releases, the
            // previous view and image.
            let view = NSImageView(frame: NSRect(origin: .zero, size: dockTile.size))
            view.imageScaling = .scaleProportionallyUpOrDown
            view.image = image
            dockTile.contentView = view
            drawn = true
        } else {
            // No saved choice, or a missing app or picture: the Dock shows the app bundle's icon.
            dockTile.contentView = nil
        }
        dockTile.display()
        return drawn
    }
}
