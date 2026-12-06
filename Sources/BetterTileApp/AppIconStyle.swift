// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Foundation

/// The App icon choices in Settings → General, in picker order. The app and its Dock tile plug-in
/// both compile this file, so they read the same stored value and pick the same picture.
///
/// A missing stored value means Dark, the default. macOS draws Dark in the current icon style
/// (Default, Dark, Clear or Tinted). The app saves `"dark"` only while the pinned tile must stay flat
/// Dark: after another icon was shown in the current Dock session, or while a custom Finder icon
/// remains. See `AppIconStyle.darkWaitsForDockKey` in the app.
enum AppIconStyle: String, CaseIterable, Identifiable {
    static let defaultsKey = "BetterTileAppIcon"
    static let defaultStyle: Self = .dark

    case dark
    case classic
    case ice

    var id: Self { self }
    var title: String {
        switch self {
        case .classic: "Classic"
        case .ice: "Ice Blue"
        case .dark: "Dark"
        }
    }

    var resourceName: String {
        let name = switch self {
        case .classic: "AppIcon"
        case .ice: "AppIconIce"
        case .dark: "AppIconDark"
        }
#if DEBUG
        return "\(name)Debug"
#else
        return name
#endif
    }

    static func selected(in defaults: UserDefaults = .standard) -> Self {
        selected(storedValue: defaults.string(forKey: defaultsKey))
    }

    /// A missing or unknown stored value means the default style.
    static func selected(storedValue: String?) -> Self {
        storedValue.flatMap(Self.init(rawValue:)) ?? defaultStyle
    }

    /// The picture a pinned Dock tile shows while BetterTile is not running, or runs with Show Dock
    /// icon off. Nil means no choice is saved: the Dock then draws the icon from the app bundle, so
    /// Dark follows the macOS icon style. A saved `"dark"` (kept until a different Dock session, or
    /// while a custom Finder icon remains) still draws the flat Dark picture.
    static func dockTileResourceName(storedValue: String?) -> String? {
        storedValue.map { selected(storedValue: $0).resourceName }
    }

    /// The distributed notification the app posts after it applies an icon. The Dock tile plug-in
    /// then reads the stored choice again. The name carries the bundle identifier, so Debug and
    /// Release tiles never react to each other.
    static func changedNotificationName(bundleIdentifier: String) -> Notification.Name {
        Notification.Name("\(bundleIdentifier).appIconChanged")
    }
}
