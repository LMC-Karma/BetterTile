import AppKit
import Foundation
import Testing
@testable import BetterTileApp

@Test(.appTestApplication, arguments: ["classic", "ice"])
@MainActor func launchReappliesASavedIconChoice(rawValue: String) {
    let defaults = MemoryDefaults()
    defaults.set(rawValue, forKey: AppIconStyle.defaultsKey)
    let expected = AppIconStyle(rawValue: rawValue) ?? .defaultStyle
    var operations: [String] = []
    let result = AppIconStyle.apply(defaults: defaults, finderIcon: FakeFinderIcon().state, currentDockSession: { "S" }, updateFinder: { style in
        #expect(style == expected)
        operations.append("Finder")
        return true
    }, updateDock: { style in
        #expect(style == expected)
        operations.append("Dock")
    }, notifyDockTile: { operations.append("Dock tile") })
    #expect(result)
    // The Dock tile plug-in reads the choice after the Finder icon and the running Dock icon change.
    #expect(operations == ["Finder", "Dock", "Dock tile"])
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == rawValue)
}

@Test(.appTestApplication) @MainActor func finderIconFailureDoesNotClearAnExistingIcon() {
    let url = URL(fileURLWithPath: "/Applications/BetterTile.app")
    #expect(!AppIconStyle.ice.updateFinderIcon(at: url, loadImage: { _ in nil }, setIcon: { _, _ in
        Issue.record("A missing alternate must not write Finder metadata")
        return true
    }))
    #expect(!AppIconStyle.ice.updateFinderIcon(at: url, loadImage: { _ in
        NSImage(size: NSSize(width: 128, height: 128))
    }, setIcon: { _, _ in false }))
    #expect(!AppIconStyle.dark.updateFinderIcon(at: url, setIcon: { _, _ in false }))
}

@Test(.appTestApplication, arguments: ["classic", "ice", "dark", "unknown-future-icon"])
func dockTileDrawsTheSavedChoice(rawValue: String) {
    // A saved choice replaces a Dock picture that may be stale. The app saves Dark only while a
    // custom Finder icon remains; then the plug-in keeps drawing flat Dark.
    let expected = (AppIconStyle(rawValue: rawValue) ?? .defaultStyle).resourceName
    #expect(AppIconStyle.dockTileResourceName(storedValue: rawValue) == expected)
}

/// The Dock loads the plug-in only when every name matches: the app's Info.plist key, the embedded
/// bundle's file name and principal class, and the Objective-C class name in the source.
@Test(.appTestApplication) func dockTilePlugInIsDeclaredAndEmbedded() throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let info = try #require(NSDictionary(contentsOf: root.appendingPathComponent("Sources/BetterTileApp/Info.plist")))
    #expect(info["NSDockTilePlugIn"] as? String == "BetterTileDockTile.docktileplugin")
    let project = try String(contentsOf: root.appendingPathComponent("BetterTile.xcodeproj/project.pbxproj"), encoding: .utf8)
    #expect(project.components(separatedBy: "WRAPPER_EXTENSION = docktileplugin;").count == 3)
    // Debug and Release use different class names, so one Dock helper can load both plug-ins.
    #expect(project.components(separatedBy: "INFOPLIST_KEY_NSPrincipalClass = BetterTileDebugDockTilePlugIn;").count == 2)
    #expect(project.components(separatedBy: "INFOPLIST_KEY_NSPrincipalClass = BetterTileDockTilePlugIn;").count == 2)
    #expect(project.contains("dstSubfolderSpec = 13;"))
    #expect(project.contains("BetterTileDockTile.docktileplugin in Embed PlugIns"))
    let source = try String(contentsOf: root.appendingPathComponent("Sources/BetterTileDockTile/BetterTileDockTilePlugIn.swift"), encoding: .utf8)
    #expect(source.contains("@objc(BetterTileDebugDockTilePlugIn)"))
    #expect(source.contains("@objc(BetterTileDockTilePlugIn)"))
}

/// The app and the plug-in read one version from the project-level settings, so a release cannot
/// ship a plug-in with an old version.
@Test(.appTestApplication) func appAndDockTilePlugInShareOneVersion() throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let project = try String(contentsOf: root.appendingPathComponent("BetterTile.xcodeproj/project.pbxproj"), encoding: .utf8)
    // One value for each project configuration (Debug and Release), none for a target.
    #expect(project.components(separatedBy: "MARKETING_VERSION = ").count == 3)
    #expect(project.components(separatedBy: "CURRENT_PROJECT_VERSION = ").count == 3)
}

// MARK: Finder icon record

/// A Finder icon on a pretend app bundle. `digest` is nil without a custom icon.
@MainActor final class FakeFinderIcon {
    var path = "/Applications/BetterTile.app"
    var build = "20"
    var digest: String?
    /// False when the icon exists but its data cannot be read.
    var readable = true
    /// True when the lookup of this bundle's own icon fails for another reason than absence, such
    /// as denied access. The icon data then cannot be read either.
    var ownIconUnknown = false
    var writes: [AppIconStyle] = []
    var succeeds = true
    /// The number of custom icon file checks, at this path and at other paths.
    var fileChecks = 0
    /// The number of icon data reads.
    var digestReads = 0
    /// Other copies of the app, found by path for the file check at another path.
    var others: [FakeFinderIcon] = []
    /// Other paths whose icon lookup fails for another reason than absence, such as denied access.
    var deniedPaths: Set<String> = []
    /// The Dock session that `apply` reads. Nil means unknown (no Dock, or the read failed).
    var dockSession: String? = "S"
    /// The number of Dock session reads.
    var dockSessionReads = 0

    init(digest: String? = nil) { self.digest = digest }

    var state: AppIconStyle.FinderIconState {
        AppIconStyle.FinderIconState(path: path, build: build,
                                     customIcon: {
                                         self.fileChecks += 1
                                         if self.ownIconUnknown { return .unknown }
                                         return self.digest != nil ? .present : .absent
                                     },
                                     customIconAtPath: { path in
                                         self.fileChecks += 1
                                         if self.deniedPaths.contains(path) { return .unknown }
                                         return self.others.first { $0.path == path }?.digest != nil ? .present : .absent
                                     },
                                     digest: {
                                         self.digestReads += 1
                                         return self.readable && !self.ownIconUnknown ? self.digest : nil
                                     })
    }

    func readDockSession() -> String? {
        dockSessionReads += 1
        return dockSession
    }

    /// Writes like `updateFinderIcon`: an alternate puts BetterTile's icon in place, Dark removes it.
    func update(_ style: AppIconStyle) -> Bool {
        writes.append(style)
        guard succeeds else { return false }
        digest = style == .defaultStyle ? nil : "betterTile-\(style.rawValue)"
        return true
    }

    @discardableResult
    func apply(_ style: AppIconStyle? = nil, defaults: UserDefaults) -> Bool {
        AppIconStyle.apply(style, defaults: defaults, finderIcon: state, currentDockSession: readDockSession,
                           updateFinder: update, updateDock: { _ in }, notifyDockTile: {})
    }

    /// A pick in Settings: the picker saves the choice, then applies it.
    @discardableResult
    func pick(_ style: AppIconStyle, defaults: UserDefaults) -> Bool {
        defaults.set(style.rawValue, forKey: AppIconStyle.defaultsKey)
        return apply(style, defaults: defaults)
    }
}

private func record(in defaults: UserDefaults) -> AppIconStyle.FinderIconRecord? {
    AppIconStyle.FinderIconRecord(stored: defaults.object(forKey: AppIconStyle.finderIconRecordKey))
}

/// Launch and the Dock policy both apply the icon. Only the first launch of a build writes Finder.
@Test(.appTestApplication) @MainActor func launchSkipsTheFinderWriteWhenTheSameIconIsInPlace() {
    let defaults = MemoryDefaults()
    defaults.set("ice", forKey: AppIconStyle.defaultsKey)
    let finder = FakeFinderIcon()
    finder.apply(defaults: defaults)
    finder.apply(defaults: defaults)
    finder.apply(defaults: defaults)
    #expect(finder.writes == [.ice])
}

@Test(.appTestApplication) @MainActor func launchWritesAgainAfterAnUpdateOrANewCopy() {
    let defaults = MemoryDefaults()
    defaults.set("classic", forKey: AppIconStyle.defaultsKey)
    let finder = FakeFinderIcon()
    finder.apply(defaults: defaults)
    // An update replaces the bundle: a new build without the custom icon.
    finder.build = "21"
    finder.digest = nil
    finder.apply(defaults: defaults)
    // A fresh copy of the same build has no custom icon either.
    finder.digest = nil
    finder.apply(defaults: defaults)
    #expect(finder.writes == [.classic, .classic, .classic])
    #expect(record(in: defaults)?.build == "21")
}

@Test(.appTestApplication) @MainActor func launchKeepsAFinderIconThatTheUserSetOverBetterTilesIcon() {
    let defaults = MemoryDefaults()
    defaults.set("ice", forKey: AppIconStyle.defaultsKey)
    let finder = FakeFinderIcon()
    finder.apply(defaults: defaults)
    finder.digest = "user"
    finder.apply(defaults: defaults)
    #expect(finder.writes == [.ice])
    // Dark later removes nothing: the icon in place is not BetterTile's.
    #expect(finder.apply(.dark, defaults: defaults))
    #expect(finder.writes == [.ice])
    #expect(finder.digest == "user")
    #expect(record(in: defaults) == nil)
}

@Test(.appTestApplication) @MainActor func anExplicitPickWritesEvenWhenTheSameIconIsInPlace() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.apply(.ice, defaults: defaults)
    finder.digest = "user"
    finder.apply(.ice, defaults: defaults)
    #expect(finder.writes == [.ice, .ice])
    #expect(finder.digest == "betterTile-ice")
}

@Test(.appTestApplication) @MainActor func aFailedClearKeepsTheRecordSoTheNextLaunchTriesAgain() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.apply(.ice, defaults: defaults)
    finder.succeeds = false
    #expect(!finder.apply(.dark, defaults: defaults))
    #expect(record(in: defaults) != nil)
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    finder.succeeds = true
    #expect(finder.apply(defaults: defaults))
    #expect(finder.writes == [.ice, .dark, .dark])
    #expect(finder.digest == nil)
    #expect(record(in: defaults) == nil)
    // The clear succeeded this time. The Dock session may still hold Ice Blue, so `"dark"` waits for
    // a launch in another Dock session.
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "dark")
    #expect(defaults.string(forKey: AppIconStyle.darkWaitsForDockKey) == "S")
    finder.dockSession = "T"
    #expect(finder.apply(defaults: defaults))
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == nil)
}

/// The app was moved, or this is a second copy: the record names another path. A matching digest
/// still proves that the icon in place is BetterTile's, so Dark removes it. The record stays,
/// because another copy at the recorded path may still use it.
@Test(.appTestApplication) @MainActor func darkRemovesBetterTilesOwnIconAtAnotherPathAndKeepsTheRecord() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.apply(.ice, defaults: defaults)
    finder.path = "/Users/me/Applications/BetterTile.app"
    finder.digest = "betterTile-ice"
    #expect(finder.apply(.dark, defaults: defaults))
    #expect(finder.writes == [.ice, .dark])
    #expect(finder.digest == nil)
    #expect(record(in: defaults) == AppIconStyle.FinderIconRecord(
        style: "ice", build: "20", path: "/Applications/BetterTile.app", digest: "betterTile-ice"))
}

/// Copy A wrote Ice Blue; copy B picks Dark. A's icon remains, so B keeps `"dark"` with a pending
/// marker. The record of A's icon runs the Finder step at A's next launch, so A's icon goes too, and
/// that launch pins the Dock session.
@Test(.appTestApplication) @MainActor func anotherCopysRecordRunsTheFinderStepWithoutASavedChoice() {
    let defaults = MemoryDefaults()
    let copyA = FakeFinderIcon()
    copyA.pick(.ice, defaults: defaults)
    let copyB = FakeFinderIcon()
    copyB.path = "/Users/me/Applications/BetterTile.app"
    copyB.others = [copyA]
    #expect(copyB.pick(.dark, defaults: defaults))
    #expect(copyB.writes.isEmpty)
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "dark")
    #expect(defaults.string(forKey: AppIconStyle.darkWaitsForDockKey) == AppIconStyle.pendingDockSession)
    #expect(record(in: defaults)?.path == copyA.path)

    #expect(copyA.apply(defaults: defaults))
    #expect(copyA.writes == [.ice, .dark])
    #expect(copyA.digest == nil)
    #expect(record(in: defaults) == nil)
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "dark")
    #expect(defaults.string(forKey: AppIconStyle.darkWaitsForDockKey) == "S")
}

/// A launch with no saved choice and no record is the common case after Dark. It skips the Finder
/// step and does no file check.
@Test(.appTestApplication) @MainActor func launchWithoutASavedChoiceOrARecordDoesNoFileCheck() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon(digest: "user")
    var notifications = 0
    let result = AppIconStyle.apply(defaults: defaults, finderIcon: finder.state,
                                    currentDockSession: finder.readDockSession, updateFinder: finder.update,
                                    updateDock: { _ in }, notifyDockTile: { notifications += 1 })
    #expect(result)
    #expect(finder.writes.isEmpty)
    #expect(finder.fileChecks == 0)
    #expect(finder.digestReads == 0)
    #expect(finder.dockSessionReads == 0)
    #expect(notifications == 1)
    #expect(defaults.string(forKey: AppIconStyle.darkWaitsForDockKey) == nil)
}

// MARK: Saved Dark choice

private let markerKey = AppIconStyle.darkWaitsForDockKey
private let pending = AppIconStyle.pendingDockSession

private func saved(_ defaults: UserDefaults) -> String? { defaults.string(forKey: AppIconStyle.defaultsKey) }
private func marker(_ defaults: UserDefaults) -> String? { defaults.string(forKey: markerKey) }

/// An explicit Dark pick with no marker and no custom icon removes the saved choice at once,
/// before it tells the Dock tile plug-in. The plug-in then reads no choice and hands the tile to the
/// Dock. No Dock lookup is needed.
@Test(.appTestApplication) @MainActor func anExplicitDarkWithoutAMarkerRemovesTheSavedChoiceBeforeTheDockTileNotification() {
    let defaults = MemoryDefaults()
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    let finder = FakeFinderIcon()
    var operations: [String] = []
    let result = AppIconStyle.apply(.dark, defaults: defaults, finderIcon: finder.state,
                                    currentDockSession: finder.readDockSession, updateFinder: finder.update,
                                    updateDock: { _ in operations.append("Dock") },
                                    notifyDockTile: { operations.append("Dock tile: \(saved(defaults) ?? "none")") })
    #expect(result)
    #expect(operations == ["Dock", "Dock tile: none"])
    #expect(saved(defaults) == nil)
    #expect(marker(defaults) == nil)
    #expect(finder.dockSessionReads == 0)
    #expect(AppIconStyle.selected(in: defaults) == .dark)
    #expect(AppIconStyle.dockTileResourceName(storedValue: saved(defaults)) == nil)
}

/// Ice Blue, then Dark: the Dock session that showed Ice Blue may keep its picture after the
/// plug-in hands the tile back. `"dark"` and the marker stay until an apply in another session.
@Test(.appTestApplication) @MainActor func iceBlueToDarkKeepsFlatDarkUntilADifferentDockSession() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.pick(.ice, defaults: defaults)
    #expect(marker(defaults) == pending)
    var notified: [String] = []
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    let result = AppIconStyle.apply(.dark, defaults: defaults, finderIcon: finder.state, currentDockSession: finder.readDockSession,
                                    updateFinder: finder.update, updateDock: { _ in },
                                    notifyDockTile: { notified.append("\(saved(defaults) ?? "none") \(marker(defaults) ?? "none")") })
    #expect(result)
    #expect(finder.writes == [.ice, .dark])
    #expect(notified == ["dark S"])
    #expect(finder.apply(defaults: defaults))
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == "S")
    finder.dockSession = "T"
    #expect(finder.apply(defaults: defaults))
    #expect(saved(defaults) == nil)
    #expect(marker(defaults) == nil)
}

/// A custom icon that BetterTile did not write keeps `"dark"` with a pending marker. Once the user
/// removes it, the current session is pinned, and a different session releases.
@Test(.appTestApplication) @MainActor func aForeignIconKeepsDarkUntilItGoesAndTheDockRestarts() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon(digest: "user")
    finder.pick(.dark, defaults: defaults)
    #expect(finder.writes.isEmpty)
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == pending)
    #expect(finder.dockSessionReads == 0)
    finder.digest = nil
    #expect(finder.apply(defaults: defaults))
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == "S")
    finder.dockSession = "T"
    #expect(finder.apply(defaults: defaults))
    #expect(saved(defaults) == nil)
    #expect(marker(defaults) == nil)
}

/// R5 live re-probe: the check of another copy's recorded path never looks inside a location where
/// macOS can raise a Files and Folders prompt, or on another volume.
@Test(.appTestApplication) func protectedLocationsCoverPromptingFoldersAndOtherVolumes() {
    let home = "/Users/me"
    let locations = AppIconStyle.ProtectedLocations(
        home: home, userFolders: ["\(home)/Desktop", "\(home)/Documents", "\(home)/Downloads"])
    for path in [
        "\(home)/Desktop", "\(home)/Documents", "\(home)/Downloads",
        "\(home)/Desktop/BetterTile.app", "\(home)/Documents/BetterTile.app",
        "\(home)/Downloads/BetterTile.app", "\(home)/Downloads/Old/Nested/BetterTile.app",
        "\(home)/Library/Mobile Documents/com~apple~CloudDocs/BetterTile.app",
        "\(home)/Library/CloudStorage/Dropbox/BetterTile.app",
        "/Volumes/USB/BetterTile.app", "/Volumes/Server/Apps/BetterTile.app",
        // Case and dot components resolve to the same folder.
        "\(home)/downloads/BetterTile.app", "/volumes/USB/BetterTile.app",
        "\(home)/Applications/../Downloads/BetterTile.app", "\(home)/./Desktop/BetterTile.app",
        // A relative path cannot be placed.
        "Downloads/BetterTile.app",
    ] {
        #expect(locations.contains(path), "\(path)")
    }
    for path in [
        "/Applications/BetterTile.app", "\(home)/Applications/BetterTile.app",
        "\(home)/DownloadsX/BetterTile.app", "\(home)/Downloads Old/BetterTile.app",
        "\(home)/DesktopApps/BetterTile.app", "\(home)/Library/Mobile/BetterTile.app",
        "/VolumesX/BetterTile.app", "\(home)/Downloads/../Applications/BetterTile.app",
        "/Users/other/Applications/BetterTile.app",
    ] {
        #expect(!locations.contains(path), "\(path)")
    }
}

/// The current locations come from `FileManager`: the user's Desktop, Documents and Downloads.
@Test(.appTestApplication) func currentProtectedLocationsNameTheUsersFolders() {
    let current = AppIconStyle.ProtectedLocations.current()
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    #expect(current.home == home)
    #expect(current.userFolders.count == 3)
    for name in ["Desktop", "Documents", "Downloads"] {
        #expect(current.contains("\(home)/\(name)/BetterTile.app"), "\(name)")
    }
    #expect(current.contains("/Volumes/USB/BetterTile.app"))
    #expect(!current.contains("/Applications/BetterTile.app"))
    #expect(!current.contains("\(home)/Applications/BetterTile.app"))
}

/// The live check skips a recorded path in a protected location and reports it absent, even when
/// that copy has an icon. It still finds the icon of a copy outside them.
@Test(.appTestApplication) @MainActor func theLiveCheckSkipsAProtectedRecordedPath() throws {
    let fileManager = FileManager.default
    let root = try resolvedTemporaryDirectory().appendingPathComponent("BetterTile-Protected-\(UUID().uuidString)")
    defer { try? fileManager.removeItem(at: root) }
    func copy(_ relativePath: String) throws -> String {
        let app = root.appendingPathComponent(relativePath)
        try fileManager.createDirectory(at: app, withIntermediateDirectories: true)
        #expect(fileManager.createFile(atPath: AppIconStyle.FinderIconState.customIconPath(bundlePath: app.path),
                                       contents: Data()))
        return app.path
    }
    let protected = try copy("Downloads/BetterTile.app")
    let volume = try copy("Volumes/USB/BetterTile.app")
    let outside = try copy("DownloadsX/BetterTile.app")
    let locations = AppIconStyle.ProtectedLocations(
        home: root.path, userFolders: [root.appendingPathComponent("Downloads").path],
        volumesRoot: root.appendingPathComponent("Volumes").path)
    let state = AppIconStyle.FinderIconState.live(bundle: .main, protectedLocations: locations)
    #expect(state.customIconAtPath(protected) == .absent)
    #expect(state.customIconAtPath(volume) == .absent)
    #expect(state.customIconAtPath(outside) == .present)
}

/// Astra E3: a recorded path whose app, or one of its parent folders, is a symbolic link counts as
/// absent, also when the link leads to a copy with an icon. `lstat` of `Icon\r` would follow such a
/// link, for example into a protected folder.
@Test(.appTestApplication) @MainActor func theLiveCheckSkipsARecordedPathThroughASymbolicLink() throws {
    let fileManager = FileManager.default
    let root = try resolvedTemporaryDirectory().appendingPathComponent("BetterTile-Link-\(UUID().uuidString)")
    defer { try? fileManager.removeItem(at: root) }
    // `Protected` stands in for a folder such as Downloads.
    let protectedFolder = root.appendingPathComponent("Protected")
    let target = protectedFolder.appendingPathComponent("BetterTile.app")
    try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
    #expect(fileManager.createFile(atPath: AppIconStyle.FinderIconState.customIconPath(bundlePath: target.path),
                                   contents: Data()))
    let apps = root.appendingPathComponent("Applications")
    try fileManager.createDirectory(at: apps, withIntermediateDirectories: true)
    let linkedApp = apps.appendingPathComponent("BetterTile.app")
    try fileManager.createSymbolicLink(at: linkedApp, withDestinationURL: target)
    let linkedFolder = root.appendingPathComponent("Linked")
    try fileManager.createSymbolicLink(at: linkedFolder, withDestinationURL: protectedFolder)
    let plain = apps.appendingPathComponent("Plain.app")
    try fileManager.createDirectory(at: plain, withIntermediateDirectories: true)
    #expect(fileManager.createFile(atPath: AppIconStyle.FinderIconState.customIconPath(bundlePath: plain.path),
                                   contents: Data()))
    let locations = AppIconStyle.ProtectedLocations(
        home: root.appendingPathComponent("Home").path, userFolders: [protectedFolder.path],
        volumesRoot: root.appendingPathComponent("Volumes").path)
    let state = AppIconStyle.FinderIconState.live(bundle: .main, protectedLocations: locations)
    // Both links lead to the copy with an icon, which the protected check alone does not see.
    #expect(fileManager.fileExists(atPath: AppIconStyle.FinderIconState.customIconPath(bundlePath: linkedApp.path)))
    #expect(!locations.contains(linkedApp.path))
    #expect(state.customIconAtPath(linkedApp.path) == .absent)
    #expect(state.customIconAtPath(linkedFolder.appendingPathComponent("BetterTile.app").path) == .absent)
    #expect(state.customIconAtPath(target.path) == .absent)
    #expect(state.customIconAtPath(plain.path) == .present)
    #expect(state.customIconAtPath(apps.appendingPathComponent("Missing.app").path) == .absent)
}

/// The temporary folder with symbolic links resolved: on macOS it lies under `/var`, a symbolic link
/// to `/private/var`, which the check of another copy skips.
func resolvedTemporaryDirectory() throws -> URL {
    let path = FileManager.default.temporaryDirectory.path
    guard let resolved = realpath(path, nil) else { throw CocoaError(.fileNoSuchFile) }
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
}

/// A value from a newer version shows Dark. Rules 2 and 3 never replace it, and it is never
/// released.
@Test(.appTestApplication) @MainActor func anUnknownSavedValueIsNeverOverwritten() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.pick(.ice, defaults: defaults)
    defaults.set("future-icon", forKey: AppIconStyle.defaultsKey)
    #expect(finder.apply(defaults: defaults))
    #expect(finder.writes == [.ice, .dark])
    #expect(saved(defaults) == "future-icon")
    #expect(marker(defaults) == "S")
    finder.dockSession = "T"
    #expect(finder.apply(defaults: defaults))
    #expect(saved(defaults) == "future-icon")
    // A forget with no icon left does not overwrite it either.
    finder.pick(.ice, defaults: defaults)
    defaults.set("future-icon", forKey: AppIconStyle.defaultsKey)
    finder.digest = nil
    #expect(finder.apply(defaults: defaults))
    #expect(record(in: defaults) == nil)
    #expect(saved(defaults) == "future-icon")
}

/// A `"dark"` from an older version may follow an alternate that the Dock still holds. A passive
/// launch pins the session and keeps the key; a launch in a different session releases.
@Test(.appTestApplication) @MainActor func aLegacyDarkWaitsOneDockSession() {
    let defaults = MemoryDefaults()
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    let finder = FakeFinderIcon()
    var notified: [String] = []
    let result = AppIconStyle.apply(defaults: defaults, finderIcon: finder.state,
                                    currentDockSession: finder.readDockSession, updateFinder: finder.update,
                                    updateDock: { _ in },
                                    notifyDockTile: { notified.append(saved(defaults) ?? "none") })
    #expect(result)
    #expect(notified == ["dark"])
    #expect(marker(defaults) == "S")
    #expect(finder.apply(defaults: defaults))
    #expect(saved(defaults) == "dark")
    finder.dockSession = "T"
    #expect(finder.apply(defaults: defaults))
    #expect(saved(defaults) == nil)
    #expect(marker(defaults) == nil)
}

// MARK: Launch retry

/// The launch could not identify the Dock: it applies once more when a Dock runs, and only once.
@Test(.appTestApplication) @MainActor func launchAppliesOnceMoreWhenTheDockAppears() {
    var sessions: [String?] = [nil, "S"]
    var applies = 0
    var waiting: [@MainActor () -> Void] = []
    AppIconStyle.applyAtLaunch(
        currentDockSession: { sessions.isEmpty ? nil : sessions.removeFirst() },
        apply: { read in applies += 1; _ = read() },
        waitForDock: { waiting.append($0) }
    )
    #expect(applies == 1)
    #expect(waiting.count == 1)
    waiting.removeFirst()()
    #expect(applies == 2)
    #expect(waiting.isEmpty)
}

/// Defaults from before the record existed: a saved alternate and no record. A launch keeps a
/// custom icon in place, because BetterTile cannot tell whether it wrote it.
@Test(.appTestApplication, arguments: ["classic", "ice"])
@MainActor func launchWithALegacyChoiceKeepsAnIconOfUnknownOwnership(rawValue: String) {
    let defaults = MemoryDefaults()
    defaults.set(rawValue, forKey: AppIconStyle.defaultsKey)
    let finder = FakeFinderIcon(digest: "user")
    #expect(finder.apply(defaults: defaults))
    #expect(finder.writes.isEmpty)
    #expect(finder.digest == "user")
    #expect(record(in: defaults) == nil)
}

/// Ghostty issue 13557. Reset clears BetterTile's icon, the user then sets their own icon in Finder,
/// and the next launch with Dark saved must keep it.
@Test(.appTestApplication) @MainActor func aFinderIconSetAfterResetSurvivesTheNextLaunch() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    defaults.set("ice", forKey: AppIconStyle.defaultsKey)
    finder.apply(.ice, defaults: defaults)
    // Reset to Default saves Dark and applies it.
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    #expect(finder.apply(.dark, defaults: defaults))
    #expect(finder.digest == nil)
    finder.digest = "user"
    #expect(finder.apply(defaults: defaults))
    #expect(finder.apply(defaults: defaults))
    #expect(finder.digest == "user")
    #expect(finder.writes == [.ice, .dark])
}

