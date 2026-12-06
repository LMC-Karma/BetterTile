import AppKit
import Foundation
import Testing
@testable import BetterTileApp

@Test(.appTestApplication) func appIconChoiceRestoresAndFallsBackToDark() {
    let defaults = MemoryDefaults()

    #expect(AppIconStyle.selected(in: defaults) == .dark)
    defaults.set("ice", forKey: AppIconStyle.defaultsKey)
    #expect(AppIconStyle.selected(in: defaults) == .ice)
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    #expect(AppIconStyle.selected(in: defaults) == .dark)
    defaults.set("unknown-future-icon", forKey: AppIconStyle.defaultsKey)
    #expect(AppIconStyle.selected(in: defaults) == .dark)
    defaults.set("classic", forKey: AppIconStyle.defaultsKey)
    #expect(AppIconStyle.selected(in: defaults) == .classic)
}

@Test(.appTestApplication) @MainActor func freshInstallPreservesAnExternalFinderIcon() {
    let defaults = MemoryDefaults()
    var dockChoices: [AppIconStyle] = []
    let result = AppIconStyle.apply(defaults: defaults, finderIcon: FakeFinderIcon(digest: "user").state, currentDockSession: { "S" }, updateFinder: { _ in
        Issue.record("A fresh install must preserve an external Finder icon")
        return false
    }, updateDock: { dockChoices.append($0) }, notifyDockTile: {})
    #expect(result)
    #expect(dockChoices == [.dark])
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == nil)
}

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

/// Ghostty issue 13557: a saved Dark choice erased the user's own Finder icon at every launch.
@Test(.appTestApplication, arguments: ["dark", "unknown-future-icon"])
@MainActor func launchWithSavedDarkLeavesAFinderIconThatBetterTileDidNotWrite(rawValue: String) {
    let defaults = MemoryDefaults()
    defaults.set(rawValue, forKey: AppIconStyle.defaultsKey)
    let finder = FakeFinderIcon(digest: "user")
    var operations: [String] = []
    let result = AppIconStyle.apply(defaults: defaults, finderIcon: finder.state, currentDockSession: { "S" }, updateFinder: { _ in
        Issue.record("Dark must not remove an icon that BetterTile did not write")
        return false
    }, updateDock: { _ in operations.append("Dock") }, notifyDockTile: { operations.append("Dock tile") })
    #expect(result)
    #expect(operations == ["Dock", "Dock tile"])
    // A custom Finder icon remains, so the saved value stays. The plug-in keeps drawing flat Dark.
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == rawValue)
}

@Test(.appTestApplication, arguments: AppIconStyle.allCases)
@MainActor func explicitIconSelectionUpdatesFinderWithoutASavedChoice(style: AppIconStyle) {
    let defaults = MemoryDefaults()
    var finderChoices: [AppIconStyle] = []
    var dockChoices: [AppIconStyle] = []
    // A custom icon that BetterTile wrote is in place, so Dark removes it.
    let finder = FakeFinderIcon(digest: "ours")
    defaults.set(AppIconStyle.FinderIconRecord(style: "ice", build: finder.build, path: finder.path, digest: "ours").stored,
                 forKey: AppIconStyle.finderIconRecordKey)
    let result = AppIconStyle.apply(style, defaults: defaults, finderIcon: finder.state, currentDockSession: { "S" }, updateFinder: {
        finderChoices.append($0)
        return true
    }, updateDock: { dockChoices.append($0) }, notifyDockTile: {})
    #expect(result)
    #expect(finderChoices == [style])
    #expect(dockChoices == [style])
}

@Test(.appTestApplication) @MainActor func explicitIconSelectionOverridesASavedChoiceEvenWhenFinderFails() {
    let defaults = MemoryDefaults()
    defaults.set("classic", forKey: AppIconStyle.defaultsKey)
    var finderChoices: [AppIconStyle] = []
    var dockChoices: [AppIconStyle] = []
    let result = AppIconStyle.apply(.ice, defaults: defaults, finderIcon: FakeFinderIcon().state, currentDockSession: { "S" }, updateFinder: {
        finderChoices.append($0)
        return false
    }, updateDock: { dockChoices.append($0) }, notifyDockTile: {})
    #expect(!result)
    #expect(finderChoices == [.ice])
    #expect(dockChoices == [.ice])
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "classic")
}

@Test(.appTestApplication) @MainActor func defaultFinderIconRemovesTheCustomIcon() {
    let url = URL(fileURLWithPath: "/Applications/BetterTile.app")
    var restored = false
    #expect(AppIconStyle.dark.updateFinderIcon(at: url, loadImage: { _ in
        Issue.record("Restoring the primary icon must not load a replacement image")
        return nil
    }, setIcon: { image, path in
        restored = image == nil && path == url.path
        return true
    }))
    #expect(restored)
}

@Test(.appTestApplication, arguments: [AppIconStyle.classic, .ice])
@MainActor func alternateFinderIconUsesTheMatchingImage(style: AppIconStyle) {
    let url = URL(fileURLWithPath: "/Applications/BetterTile.app")
    let image = NSImage(size: NSSize(width: 128, height: 128))
    var updated = false
    let result = style.updateFinderIcon(at: url, loadImage: { name in
        #expect(name == style.resourceName)
        return image
    }, setIcon: { selectedImage, path in
        updated = selectedImage === image && path == url.path
        return true
    })
    #expect(result)
    #expect(updated)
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

@Test(.appTestApplication) @MainActor func finderIconRequiresAnAppBundleURL() {
    for url in [URL(fileURLWithPath: "/tmp/BetterTile"), URL(string: "https://example.com/BetterTile.app")!] {
        #expect(!AppIconStyle.dark.updateFinderIcon(at: url, setIcon: { _, _ in
            Issue.record("Only the local app bundle may receive Finder metadata")
            return true
        }))
    }
}

@Test(.appTestApplication) func appIconVariantsPreserveSourceGeometry() throws {
    let resources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources")
    let source = resources.appendingPathComponent("AppIcon.icon")
    func document(_ bundle: URL) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: bundle.appendingPathComponent("icon.json"))) as? [String: Any])
    }
    func geometry(_ document: [String: Any]) throws -> [String: Any] {
        var result = document
        result.removeValue(forKey: "fill")
        result["groups"] = try #require(result["groups"] as? [[String: Any]]).map { group in
            var group = group
            group.removeValue(forKey: "shadow")
            group.removeValue(forKey: "translucency")
            return group
        }
        return result
    }
    func outlines(_ url: URL) throws -> [[String: String]] {
        let svg = try XMLDocument(contentsOf: url)
        let marked = try svg.nodes(forXPath: "//*[local-name()='rect' and contains(@id, '-outline')]")
        let rectangles = try marked.isEmpty ? svg.nodes(forXPath: "//*[local-name()='rect']") : marked
        return try rectangles.map { node in
            let element = try #require(node as? XMLElement)
            return Dictionary(uniqueKeysWithValues: try ["x", "y", "width", "height", "rx"].map { name in
                (name, try #require(element.attribute(forName: name)?.stringValue))
            })
        }
    }
    let expected = try geometry(document(source))
    for name in ["AppIconIce", "AppIconDark", "AppIconDebug", "AppIconIceDebug", "AppIconDarkDebug"] {
        let bundle = resources.appendingPathComponent("\(name).icon")
        var actual = try document(bundle)
        if name.hasSuffix("Debug") {
            var groups = try #require(actual["groups"] as? [[String: Any]])
            let badgeIndex = try #require(groups.firstIndex { $0["name"] as? String == "Debug" })
            #expect(badgeIndex == 0, "\(name): the Debug badge must be above the panes")
            #expect(
                try Data(contentsOf: bundle.appendingPathComponent("Assets/03-DebugBadge.svg"))
                    == Data(contentsOf: resources.appendingPathComponent("AppIconDarkDebug.icon/Assets/03-DebugBadge.svg")),
                "\(name) must use the same Debug badge as the Dark Debug icon"
            )
            groups.remove(at: badgeIndex)
            actual["groups"] = groups
        }
        #expect(try NSDictionary(dictionary: geometry(actual)).isEqual(to: expected), "\(name) must preserve the source layers and positions")
        for file in ["00-TrafficLights.svg", "01-LeftPanes.svg", "02-RightPane.svg"] {
            let originalURL = source.appendingPathComponent("Assets/\(file)")
            let copyURL = bundle.appendingPathComponent("Assets/\(file)")
            if (name.contains("Ice") || name.contains("Dark")) && file != "00-TrafficLights.svg" {
                #expect(try outlines(copyURL) == outlines(originalURL), "\(name)/\(file) must preserve each pane outline")
                let originalRoot = try #require(XMLDocument(contentsOf: originalURL).rootElement())
                let copyRoot = try #require(XMLDocument(contentsOf: copyURL).rootElement())
                for attribute in ["width", "height", "viewBox"] {
                    #expect(copyRoot.attribute(forName: attribute)?.stringValue == originalRoot.attribute(forName: attribute)?.stringValue)
                }
            } else {
                #expect(try Data(contentsOf: copyURL) == Data(contentsOf: originalURL), "\(name)/\(file) must remain an exact copy")
            }
        }
        if name.hasSuffix("Debug") {
            let base = resources.appendingPathComponent("\(name.replacingOccurrences(of: "Debug", with: "")).icon")
            #expect(try NSDictionary(dictionary: actual).isEqual(to: document(base)), "\(name) must match its base appearance plus the Debug badge")
            for file in ["00-TrafficLights.svg", "01-LeftPanes.svg", "02-RightPane.svg"] {
                #expect(try Data(contentsOf: bundle.appendingPathComponent("Assets/\(file)")) == Data(contentsOf: base.appendingPathComponent("Assets/\(file)")))
            }
        }
    }
}

@Test(.appTestApplication) @MainActor func freshInstallStillNotifiesTheDockTileWithoutAChoice() {
    let defaults = MemoryDefaults()
    var notifications = 0
    AppIconStyle.apply(defaults: defaults, finderIcon: FakeFinderIcon().state, currentDockSession: { "S" }, updateFinder: { _ in true }, updateDock: { _ in },
                       notifyDockTile: { notifications += 1 })
    #expect(notifications == 1)
}

@Test(.appTestApplication) func dockTileKeepsTheBundleIconWithoutASavedChoice() {
    #expect(AppIconStyle.dockTileResourceName(storedValue: nil) == nil)
}

@Test(.appTestApplication, arguments: ["classic", "ice", "dark", "unknown-future-icon"])
func dockTileDrawsTheSavedChoice(rawValue: String) {
    // A saved choice replaces a Dock picture that may be stale. The app saves Dark only while a
    // custom Finder icon remains; then the plug-in keeps drawing flat Dark.
    let expected = (AppIconStyle(rawValue: rawValue) ?? .defaultStyle).resourceName
    #expect(AppIconStyle.dockTileResourceName(storedValue: rawValue) == expected)
}

@Test(.appTestApplication) func dockTileNotificationNamesStaySeparatePerVariant() {
    var posted: [Notification.Name] = []
    AppIconStyle.postChangedNotification(bundleIdentifier: "com.lmckarma.BetterTile.debug") { posted.append($0) }
    AppIconStyle.postChangedNotification(bundleIdentifier: "com.lmckarma.BetterTile") { posted.append($0) }
    AppIconStyle.postChangedNotification(bundleIdentifier: nil) { posted.append($0) }
    #expect(posted.map(\.rawValue) == [
        "com.lmckarma.BetterTile.debug.appIconChanged",
        "com.lmckarma.BetterTile.appIconChanged",
    ])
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

@Test(.appTestApplication) @MainActor func finderIconWriteStoresARecordOfWhatBetterTileWrote() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    #expect(finder.apply(.ice, defaults: defaults))
    #expect(record(in: defaults) == AppIconStyle.FinderIconRecord(
        style: "ice", build: "20", path: "/Applications/BetterTile.app", digest: "betterTile-ice"))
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

@Test(.appTestApplication) @MainActor func darkRemovesOnlyTheIconThatBetterTileWrote() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.apply(.classic, defaults: defaults)
    #expect(finder.apply(.dark, defaults: defaults))
    #expect(finder.writes == [.classic, .dark])
    #expect(finder.digest == nil)
    #expect(record(in: defaults) == nil)
}

@Test(.appTestApplication) @MainActor func darkWithoutARecordLeavesTheFinderIconAlone() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon(digest: "user")
    #expect(finder.apply(.dark, defaults: defaults))
    #expect(finder.writes.isEmpty)
    #expect(finder.digest == "user")
}

@Test(.appTestApplication) @MainActor func darkForgetsARecordWhenTheIconIsGone() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.apply(.ice, defaults: defaults)
    // Sparkle replaced the bundle, then the user set an icon before the next BetterTile launch.
    finder.digest = nil
    #expect(finder.apply(.dark, defaults: defaults))
    #expect(record(in: defaults) == nil)
    finder.digest = "user"
    #expect(finder.apply(.dark, defaults: defaults))
    #expect(finder.writes == [.ice])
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

@Test(.appTestApplication) @MainActor func aFailedWriteKeepsTheEarlierRecord() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.apply(.ice, defaults: defaults)
    finder.succeeds = false
    #expect(!finder.apply(.classic, defaults: defaults))
    #expect(record(in: defaults)?.style == "ice")
}

/// A record without a digest (the icon data could not be read after the write) cannot prove that
/// the icon in place is BetterTile's. Dark keeps a replacement that the user set since then.
@Test(.appTestApplication) @MainActor func darkKeepsAUserIconWhenTheRecordHasNoDigest() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon(digest: "user")
    defaults.set(AppIconStyle.FinderIconRecord(style: "ice", build: "20", path: finder.path, digest: nil).stored,
                 forKey: AppIconStyle.finderIconRecordKey)
    #expect(finder.apply(.dark, defaults: defaults))
    #expect(finder.writes.isEmpty)
    #expect(finder.digest == "user")
    // The record can never prove ownership, so it goes.
    #expect(record(in: defaults) == nil)
}

/// An icon that cannot be read now may still be BetterTile's. Dark keeps the icon and the record,
/// so a later Dark or Reset can still remove it.
@Test(.appTestApplication) @MainActor func darkKeepsTheRecordWhenTheCurrentIconCannotBeRead() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.apply(.ice, defaults: defaults)
    finder.readable = false
    #expect(finder.apply(.dark, defaults: defaults))
    #expect(finder.writes == [.ice])
    #expect(record(in: defaults)?.digest == "betterTile-ice")
    finder.readable = true
    #expect(finder.apply(.dark, defaults: defaults))
    #expect(finder.writes == [.ice, .dark])
    #expect(finder.digest == nil)
    #expect(record(in: defaults) == nil)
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

/// A moved app with an icon that the user set: the digest does not match, so Dark keeps the icon.
/// The record names another path, so it stays for that copy.
@Test(.appTestApplication) @MainActor func darkKeepsAUserIconOnAMovedApp() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.apply(.ice, defaults: defaults)
    finder.path = "/Users/me/Applications/BetterTile.app"
    finder.digest = "user"
    #expect(finder.apply(.dark, defaults: defaults))
    #expect(finder.writes == [.ice])
    #expect(finder.digest == "user")
    #expect(record(in: defaults)?.path == "/Applications/BetterTile.app")
}

/// A moved app whose icon is gone (for example after an update), with another path's record: Dark
/// writes nothing and leaves that record alone.
@Test(.appTestApplication) @MainActor func darkLeavesAnotherPathsRecordWhenNoIconIsInPlace() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.apply(.ice, defaults: defaults)
    finder.path = "/Users/me/Applications/BetterTile.app"
    finder.digest = nil
    #expect(finder.apply(.dark, defaults: defaults))
    #expect(finder.writes == [.ice])
    #expect(record(in: defaults)?.path == "/Applications/BetterTile.app")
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

/// Defaults after Dark was applied in another copy: no saved choice, and the record of this copy's
/// Ice Blue icon. `prepare` then changes this copy's icon before its launch.
@MainActor private func launchWithARecordAndNoSavedChoice(
    _ prepare: (FakeFinderIcon) -> Void
) -> (finder: FakeFinderIcon, defaults: MemoryDefaults, result: Bool) {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.apply(.ice, defaults: defaults)
    // The other copy released its saved Dark: no key and no marker remain.
    defaults.removeObject(forKey: AppIconStyle.darkWaitsForDockKey)
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == nil)
    prepare(finder)
    let result = finder.apply(defaults: defaults)
    return (finder, defaults, result)
}

@Test(.appTestApplication) @MainActor func launchWithARecordAndNoSavedChoiceKeepsAUserIcon() {
    let (finder, defaults, result) = launchWithARecordAndNoSavedChoice { $0.digest = "user" }
    #expect(result)
    #expect(finder.writes == [.ice])
    #expect(finder.digest == "user")
    // The record names this path and cannot prove ownership of the icon in place, so it goes.
    #expect(record(in: defaults) == nil)
    // Without a saved value, the user's icon stays the Dock's picture.
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == nil)
    #expect(defaults.string(forKey: AppIconStyle.darkWaitsForDockKey) == nil)
}

@Test(.appTestApplication) @MainActor func launchWithARecordAndNoSavedChoiceKeepsAnUnreadableIcon() {
    let (finder, defaults, result) = launchWithARecordAndNoSavedChoice {
        $0.readable = false
        $0.digestReads = 0
    }
    #expect(result)
    // The record ran the Finder step: it tried to read the icon, then kept it.
    #expect(finder.digestReads == 1)
    #expect(finder.writes == [.ice])
    #expect(finder.digest == "betterTile-ice")
    #expect(record(in: defaults)?.digest == "betterTile-ice")
}

/// The failed clear leaves BetterTile's icon, so the Dock may show it: `"dark"` comes back with a
/// pending marker, and the plug-in draws flat Dark.
@Test(.appTestApplication) @MainActor func launchWithARecordAndNoSavedChoiceKeepsTheRecordWhenTheClearFails() {
    let (finder, defaults, result) = launchWithARecordAndNoSavedChoice { $0.succeeds = false }
    #expect(!result)
    #expect(finder.writes == [.ice, .dark])
    #expect(finder.digest == "betterTile-ice")
    #expect(record(in: defaults)?.digest == "betterTile-ice")
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "dark")
    #expect(defaults.string(forKey: AppIconStyle.darkWaitsForDockKey) == AppIconStyle.pendingDockSession)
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

/// Keeps values in memory and counts the writes of the Dock-wait marker.
private final class CountingDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    var markerWrites = 0
    override func object(forKey key: String) -> Any? { values[key] }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func set(_ value: Any?, forKey key: String) {
        if key == AppIconStyle.darkWaitsForDockKey { markerWrites += 1 }
        values[key] = value
    }
    override func removeObject(forKey key: String) { values[key] = nil }
}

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

/// `"pending"` never releases the saved choice. A later apply in a known session pins it.
@Test(.appTestApplication) @MainActor func aClearWithAnUnknownDockSessionWaitsForAKnownOne() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.pick(.ice, defaults: defaults)
    finder.dockSession = nil
    finder.pick(.dark, defaults: defaults)
    #expect(marker(defaults) == pending)
    #expect(finder.apply(defaults: defaults))
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == pending)
    finder.dockSession = "S"
    #expect(finder.apply(defaults: defaults))
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == "S")
    finder.dockSession = "T"
    #expect(finder.apply(defaults: defaults))
    #expect(saved(defaults) == nil)
    #expect(marker(defaults) == nil)
}

/// A launch with a saved alternate marks a pending session. An update then removes the icon, and
/// Dark in session S pins S.
@Test(.appTestApplication) @MainActor func anAlternateAtLaunchMarksAPendingSession() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.pick(.classic, defaults: defaults)
    defaults.removeObject(forKey: markerKey)
    #expect(finder.apply(defaults: defaults))
    #expect(marker(defaults) == pending)
    finder.digest = nil
    finder.pick(.dark, defaults: defaults)
    #expect(finder.writes == [.classic])
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == "S")
}

/// After another copy released the saved Dark, this copy launches with only its own record. The
/// clear shows that the Dock session may hold this copy's picture, so `"dark"` comes back with a
/// marker.
@Test(.appTestApplication) @MainActor func aRecordTriggeredClearWritesDarkAndTheMarker() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.pick(.ice, defaults: defaults)
    defaults.removeObject(forKey: AppIconStyle.defaultsKey)
    defaults.removeObject(forKey: markerKey)
    #expect(finder.apply(defaults: defaults))
    #expect(finder.writes == [.ice, .dark])
    #expect(record(in: defaults) == nil)
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == "S")
}

/// The record of this path with no icon left (for example after an update): the record goes, and
/// `"dark"` with a marker comes back, because the Dock session may still hold the old picture.
@Test(.appTestApplication) @MainActor func aForgetWithNoIconLeftWritesDarkAndTheMarker() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.pick(.ice, defaults: defaults)
    defaults.removeObject(forKey: AppIconStyle.defaultsKey)
    defaults.removeObject(forKey: markerKey)
    finder.digest = nil
    #expect(finder.apply(defaults: defaults))
    #expect(finder.writes == [.ice])
    #expect(record(in: defaults) == nil)
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == "S")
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

/// The record names another copy whose icon remains: that copy's picture may be on the tile, so
/// `"dark"` stays pending. Once that icon is gone, the normal rule applies.
@Test(.appTestApplication) @MainActor func anotherCopysRemainingIconKeepsDarkPending() {
    let defaults = MemoryDefaults()
    let copyA = FakeFinderIcon()
    copyA.pick(.ice, defaults: defaults)
    let copyB = FakeFinderIcon()
    copyB.path = "/Users/me/Applications/BetterTile.app"
    copyB.others = [copyA]
    copyB.pick(.dark, defaults: defaults)
    #expect(copyB.writes.isEmpty)
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == pending)
    copyA.digest = nil
    #expect(copyB.apply(defaults: defaults))
    #expect(marker(defaults) == "S")
    copyB.dockSession = "T"
    #expect(copyB.apply(defaults: defaults))
    #expect(saved(defaults) == nil)
    #expect(marker(defaults) == nil)
    // The other copy's record stays; it belongs to copy A.
    #expect(record(in: defaults)?.path == copyA.path)
}

/// Two copies, sessions S, T and U. Copy B's Dark in S is pending while copy A's Ice Blue remains.
/// The Dock restarts into T with A's icon still there, so T may hold A's picture. A's icon is
/// removed by hand in T; B's launch in T pins T, and only a launch in U releases.
@Test(.appTestApplication) @MainActor func twoCopiesReleaseOnlyAfterTheSessionThatSawTheIcon() {
    let defaults = MemoryDefaults()
    let copyA = FakeFinderIcon()
    copyA.pick(.ice, defaults: defaults)
    let copyB = FakeFinderIcon()
    copyB.path = "/Users/me/Applications/BetterTile.app"
    copyB.others = [copyA]
    copyB.pick(.dark, defaults: defaults)
    #expect(marker(defaults) == pending)
    copyB.dockSession = "T"
    #expect(copyB.apply(defaults: defaults))
    #expect(marker(defaults) == pending)
    copyA.digest = nil
    #expect(copyB.apply(defaults: defaults))
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == "T")
    copyB.dockSession = "U"
    #expect(copyB.apply(defaults: defaults))
    #expect(saved(defaults) == nil)
    #expect(marker(defaults) == nil)
}

/// Astra E1: a lookup error on the recorded path is not absence. While copy B cannot inspect copy
/// A's path, the marker stays pending in S and in T, also after A's icon is gone. Only a confirmed
/// absence pins the session (T), and only a launch in a different session (U) releases.
@Test(.appTestApplication) @MainActor func anUnreadableRecordedPathKeepsTheMarkerPending() {
    let defaults = MemoryDefaults()
    let copyA = FakeFinderIcon()
    copyA.pick(.ice, defaults: defaults)
    let copyB = FakeFinderIcon()
    copyB.path = "/Users/me/Applications/BetterTile.app"
    copyB.others = [copyA]
    copyB.deniedPaths = [copyA.path]
    copyB.pick(.dark, defaults: defaults)
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == pending)
    // A's icon is gone, but B cannot confirm it.
    copyA.digest = nil
    #expect(copyB.apply(defaults: defaults))
    #expect(marker(defaults) == pending)
    copyB.dockSession = "T"
    #expect(copyB.apply(defaults: defaults))
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == pending)
    #expect(copyB.dockSessionReads == 0)
    // Access returns: the absence is confirmed, so T is pinned and the key stays.
    copyB.deniedPaths = []
    #expect(copyB.apply(defaults: defaults))
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == "T")
    copyB.dockSession = "U"
    #expect(copyB.apply(defaults: defaults))
    #expect(saved(defaults) == nil)
    #expect(marker(defaults) == nil)
}

/// Astra E2: a lookup error on this bundle's own icon is not absence either. With a record of this
/// path and no saved choice, a passive launch keeps the record and writes neither preference. With
/// `"dark"` saved, the marker goes to pending and nothing is released, also in a different session.
/// Astra E3: the record stays also when it has no digest.
@Test(.appTestApplication, arguments: [false, true])
@MainActor func anUnreadableOwnIconCountsAsARemainingIcon(recordWithoutDigest: Bool) {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.pick(.ice, defaults: defaults)
    defaults.removeObject(forKey: AppIconStyle.defaultsKey)
    defaults.removeObject(forKey: AppIconStyle.darkWaitsForDockKey)
    if recordWithoutDigest {
        var stored = defaults.object(forKey: AppIconStyle.finderIconRecordKey) as? [String: String]
        stored?["digest"] = nil
        defaults.set(stored, forKey: AppIconStyle.finderIconRecordKey)
    }
    let record = defaults.object(forKey: AppIconStyle.finderIconRecordKey) as? [String: String]
    #expect(record?["path"] == finder.path)
    #expect((record?["digest"] == nil) == recordWithoutDigest)
    finder.ownIconUnknown = true
    for _ in 0..<2 {
        #expect(finder.apply(defaults: defaults))
        #expect(defaults.object(forKey: AppIconStyle.finderIconRecordKey) as? [String: String] == record)
        #expect(saved(defaults) == nil)
        #expect(marker(defaults) == nil)
    }
    #expect(finder.writes == [.ice])
    #expect(finder.dockSessionReads == 0)

    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    defaults.set("S", forKey: AppIconStyle.darkWaitsForDockKey)
    finder.dockSession = "T"
    #expect(finder.apply(defaults: defaults))
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == pending)
    #expect(defaults.object(forKey: AppIconStyle.finderIconRecordKey) as? [String: String] == record)
    #expect(finder.writes == [.ice])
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

/// Fable E3: the data volume's `/System/Volumes/Data` prefix names the same folders.
@Test(.appTestApplication) func protectedLocationsIgnoreTheDataVolumePrefix() {
    let home = "/Users/me"
    let locations = AppIconStyle.ProtectedLocations(home: home, userFolders: ["\(home)/Downloads"])
    #expect(locations.contains("/System/Volumes/Data\(home)/Downloads/BetterTile.app"))
    #expect(locations.contains("/system/volumes/data\(home)/Library/CloudStorage/Box/BetterTile.app"))
    #expect(locations.contains("/System/Volumes/Data/Volumes/USB/BetterTile.app"))
    #expect(!locations.contains("/System/Volumes/Data/Applications/BetterTile.app"))
    #expect(!locations.contains("/System/Volumes/Preboot\(home)/Downloads/BetterTile.app"))
}

/// The temporary folder with symbolic links resolved: on macOS it lies under `/var`, a symbolic link
/// to `/private/var`, which the check of another copy skips.
func resolvedTemporaryDirectory() throws -> URL {
    let path = FileManager.default.temporaryDirectory.path
    guard let resolved = realpath(path, nil) else { throw CocoaError(.fileNoSuchFile) }
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
}

/// The live check of this bundle's own icon uses `lstat` too: a folder that BetterTile may not read
/// gives unknown, which counts as a remaining icon.
@Test(.appTestApplication) @MainActor func theLiveOwnIconLookupReportsAnUnreadableIconAsUnknown() throws {
    let fileManager = FileManager.default
    let root = fileManager.temporaryDirectory.appendingPathComponent("BetterTile-OwnIcon-\(UUID().uuidString)")
    defer { try? fileManager.removeItem(at: root) }
    let locked = root.appendingPathComponent("Locked")
    let app = locked.appendingPathComponent("BetterTile.app")
    try fileManager.createDirectory(at: app, withIntermediateDirectories: true)
    let bundle = try #require(Bundle(url: app))
    let state = AppIconStyle.FinderIconState.live(bundle: bundle)
    #expect(state.customIcon() == .absent)
    #expect(!state.hasCustomIcon())
    try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    defer { try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
    #expect(state.customIcon() == .unknown)
    #expect(state.hasCustomIcon())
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

/// Fable B1: without a saved value, a user's own icon after the release stays the Dock's picture.
/// Neither another copy's record nor a user icon (a digest other than the record's) on either path
/// writes a key or a marker, and the user icon survives both launches.
@Test(.appTestApplication, arguments: [false, true])
@MainActor func withoutASavedValueNoIconWritesAKeyOrAMarker(iconOnTheRecordedPath: Bool) {
    let defaults = MemoryDefaults()
    let copyA = FakeFinderIcon()
    copyA.pick(.ice, defaults: defaults)
    defaults.removeObject(forKey: AppIconStyle.defaultsKey)
    defaults.removeObject(forKey: markerKey)
    #expect(record(in: defaults)?.digest == "betterTile-ice")
    copyA.digest = iconOnTheRecordedPath ? "user-A" : nil
    let copyB = FakeFinderIcon(digest: iconOnTheRecordedPath ? nil : "user-B")
    copyB.path = "/Users/me/Applications/BetterTile.app"
    copyB.others = [copyA]
    #expect(copyB.apply(defaults: defaults))
    #expect(copyB.apply(defaults: defaults))
    #expect(copyB.writes.isEmpty)
    #expect(copyA.writes == [.ice])
    #expect(copyA.digest == (iconOnTheRecordedPath ? "user-A" : nil))
    #expect(copyB.digest == (iconOnTheRecordedPath ? nil : "user-B"))
    #expect(saved(defaults) == nil)
    #expect(marker(defaults) == nil)
    #expect(copyB.dockSessionReads == 0)
}

/// Rule 1 wins over rule 2: a clear on a moved copy while the recorded copy still has its icon.
@Test(.appTestApplication) @MainActor func aClearWhileAnotherPathHasAnIconStaysPending() {
    let defaults = MemoryDefaults()
    let copyA = FakeFinderIcon()
    copyA.pick(.ice, defaults: defaults)
    let copyB = FakeFinderIcon(digest: "betterTile-ice")
    copyB.path = "/Users/me/Applications/BetterTile.app"
    copyB.others = [copyA]
    copyB.pick(.dark, defaults: defaults)
    #expect(copyB.writes == [.dark])
    #expect(copyB.digest == nil)
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == pending)
    #expect(copyB.dockSessionReads == 0)
}

/// A failed clear keeps `"dark"` and a pending marker, also when no custom icon remains afterwards
/// (for example a partial removal).
@Test(.appTestApplication) @MainActor func aFailedClearKeepsTheSavedDarkChoice() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.pick(.ice, defaults: defaults)
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    defaults.set("S", forKey: markerKey)
    let result = AppIconStyle.apply(.dark, defaults: defaults, finderIcon: finder.state,
                                    currentDockSession: finder.readDockSession,
                                    updateFinder: { _ in finder.digest = nil; return false },
                                    updateDock: { _ in }, notifyDockTile: {})
    #expect(!result)
    #expect(finder.digest == nil)
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == pending)
}

/// While a failed clear leaves BetterTile's icon in place, each launch tries again and keeps
/// `"dark"`.
@Test(.appTestApplication) @MainActor func aFailedClearKeepsTheSavedDarkChoiceAcrossLaunches() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.pick(.ice, defaults: defaults)
    finder.succeeds = false
    #expect(!finder.pick(.dark, defaults: defaults))
    #expect(saved(defaults) == "dark")
    finder.dockSession = "T"
    #expect(!finder.apply(defaults: defaults))
    #expect(finder.writes == [.ice, .dark, .dark])
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == pending)
}

@Test(.appTestApplication) @MainActor func savedDarkStaysWhileBetterTilesIconCannotBeRead() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.pick(.ice, defaults: defaults)
    finder.readable = false
    finder.pick(.dark, defaults: defaults)
    finder.dockSession = "T"
    #expect(finder.apply(defaults: defaults))
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == pending)
    #expect(record(in: defaults) != nil)
}

/// An alternate pick over a pinned session makes the marker pending again; Dark in the same session
/// pins that session again, and the key stays.
@Test(.appTestApplication) @MainActor func anAlternateOverAPinnedSessionIsPendingAgain() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.pick(.ice, defaults: defaults)
    finder.pick(.dark, defaults: defaults)
    #expect(marker(defaults) == "S")
    finder.pick(.classic, defaults: defaults)
    #expect(saved(defaults) == "classic")
    #expect(marker(defaults) == pending)
    finder.pick(.dark, defaults: defaults)
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == "S")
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

/// An unknown session at a passive launch with a legacy `"dark"` stays pending.
@Test(.appTestApplication) @MainActor func aLegacyDarkWithAnUnknownSessionIsPending() {
    let defaults = MemoryDefaults()
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    let finder = FakeFinderIcon()
    finder.dockSession = nil
    #expect(finder.apply(defaults: defaults))
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == pending)
}

/// Each apply writes the marker only when its value changes.
@Test(.appTestApplication) @MainActor func theMarkerIsWrittenOnlyWhenItChanges() {
    let defaults = CountingDefaults()
    let finder = FakeFinderIcon()
    finder.pick(.ice, defaults: defaults)
    finder.apply(defaults: defaults)
    finder.pick(.ice, defaults: defaults)
    #expect(defaults.markerWrites == 1)
    finder.pick(.dark, defaults: defaults)
    finder.apply(defaults: defaults)
    finder.apply(defaults: defaults)
    #expect(marker(defaults) == "S")
    #expect(defaults.markerWrites == 2)
}

/// Classic and Ice Blue stay saved, also when Dark was saved before an explicit pick that did not
/// write it first. In the second part the Finder step succeeds and no custom icon remains, so only
/// the applied style keeps `"dark"`.
@Test(.appTestApplication, arguments: [AppIconStyle.classic, .ice])
@MainActor func onlyDarkRemovesTheSavedChoice(style: AppIconStyle) {
    let defaults = MemoryDefaults()
    defaults.set(style.rawValue, forKey: AppIconStyle.defaultsKey)
    let finder = FakeFinderIcon()
    #expect(finder.apply(style, defaults: defaults))
    #expect(finder.apply(defaults: defaults))
    #expect(saved(defaults) == style.rawValue)
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    let iconless = FakeFinderIcon()
    iconless.dockSession = "T"
    let result = AppIconStyle.apply(style, defaults: defaults, finderIcon: iconless.state,
                                    currentDockSession: iconless.readDockSession,
                                    updateFinder: { _ in true }, updateDock: { _ in }, notifyDockTile: {})
    #expect(result)
    #expect(iconless.digest == nil)
    #expect(saved(defaults) == "dark")
    #expect(marker(defaults) == pending)
}

/// A newer version may save a choice this version does not know. It shows Dark but stays saved.
@Test(.appTestApplication) @MainActor func launchKeepsAnUnknownSavedChoice() {
    let defaults = MemoryDefaults()
    defaults.set("future-icon", forKey: AppIconStyle.defaultsKey)
    let finder = FakeFinderIcon()
    #expect(finder.apply(defaults: defaults))
    #expect(finder.writes.isEmpty)
    #expect(saved(defaults) == "future-icon")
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

@Test(.appTestApplication) @MainActor func launchDoesNotWaitWhenTheDockIsKnownOrNotRead() {
    var waits = 0
    AppIconStyle.applyAtLaunch(currentDockSession: { "S" }, apply: { _ = $0() }, waitForDock: { _ in waits += 1 })
    AppIconStyle.applyAtLaunch(currentDockSession: { nil }, apply: { _ in }, waitForDock: { _ in waits += 1 })
    #expect(waits == 0)
}

/// A retry that still finds no Dock does not wait again.
@Test(.appTestApplication) @MainActor func launchRetriesOnlyOnce() {
    var applies = 0
    var waiting: [@MainActor () -> Void] = []
    AppIconStyle.applyAtLaunch(currentDockSession: { nil }, apply: { applies += 1; _ = $0() },
                               waitForDock: { waiting.append($0) })
    waiting.removeFirst()()
    #expect(applies == 2)
    #expect(waiting.isEmpty)
}

@Test(.appTestApplication) func appIconChoicesFollowThePickerOrder() {
    #expect(AppIconStyle.allCases == [.dark, .classic, .ice])
}

/// A moved app keeps its Finder icon, but the record names the old path. A launch cannot prove
/// that the icon in place is BetterTile's, so it keeps it.
@Test(.appTestApplication) @MainActor func launchKeepsAUserIconOnAMovedApp() {
    let defaults = MemoryDefaults()
    defaults.set("ice", forKey: AppIconStyle.defaultsKey)
    let finder = FakeFinderIcon()
    finder.apply(defaults: defaults)
    finder.path = "/Users/me/Applications/BetterTile.app"
    finder.digest = "user"
    #expect(finder.apply(defaults: defaults))
    #expect(finder.writes == [.ice])
    #expect(finder.digest == "user")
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

/// An update or a replacement bundle has no custom icon. A launch puts the saved alternate back,
/// with or without a record from the earlier bundle.
@Test(.appTestApplication) @MainActor func launchReappliesTheSavedAlternateOnAReplacementBundle() {
    let defaults = MemoryDefaults()
    defaults.set("ice", forKey: AppIconStyle.defaultsKey)
    let finder = FakeFinderIcon()
    #expect(finder.apply(defaults: defaults))
    finder.path = "/Users/me/Applications/BetterTile.app"
    finder.build = "21"
    finder.digest = nil
    #expect(finder.apply(defaults: defaults))
    #expect(finder.writes == [.ice, .ice])
    #expect(record(in: defaults) == AppIconStyle.FinderIconRecord(
        style: "ice", build: "21", path: "/Users/me/Applications/BetterTile.app", digest: "betterTile-ice"))
}

/// A launch with a changed choice writes over an icon that BetterTile can prove it wrote, for
/// example after an explicit pick could not write.
@Test(.appTestApplication) @MainActor func launchReplacesBetterTilesOwnIconWithTheSavedChoice() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.apply(.ice, defaults: defaults)
    defaults.set("classic", forKey: AppIconStyle.defaultsKey)
    #expect(finder.apply(defaults: defaults))
    #expect(finder.writes == [.ice, .classic])
    #expect(record(in: defaults)?.style == "classic")
    // A user icon in the same situation stays.
    defaults.set("ice", forKey: AppIconStyle.defaultsKey)
    finder.digest = "user"
    #expect(finder.apply(defaults: defaults))
    #expect(finder.writes == [.ice, .classic])
    #expect(finder.digest == "user")
}

/// An explicit pick of an alternate in Settings still writes over any icon.
@Test(.appTestApplication) @MainActor func anExplicitPickWritesOverAnIconOfUnknownOwnership() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon(digest: "user")
    finder.path = "/Users/me/Applications/BetterTile.app"
    #expect(finder.apply(.classic, defaults: defaults))
    #expect(finder.writes == [.classic])
    #expect(finder.digest == "betterTile-classic")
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

@Test(.appTestApplication) func finderIconRecordIgnoresAnIncompleteStoredValue() {
    #expect(AppIconStyle.FinderIconRecord(stored: nil) == nil)
    #expect(AppIconStyle.FinderIconRecord(stored: ["style": "ice"]) == nil)
    #expect(AppIconStyle.FinderIconRecord(stored: "ice") == nil)
    let full = AppIconStyle.FinderIconRecord(style: "ice", build: "20", path: "/A.app", digest: nil)
    #expect(AppIconStyle.FinderIconRecord(stored: full.stored) == full)
}

/// The Dock policy runs after launch and when Show Dock icon turns on. It must not write Finder or
/// post a second change: launch already did both.
@Test(.appTestApplication) func dockPolicyOnlyShowsTheIconInTheDock() throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let source = try String(contentsOf: root.appendingPathComponent("Sources/BetterTileApp/BetterTileModel.swift"), encoding: .utf8)
    let start = try #require(source.range(of: "private func applyDockPolicy()"))
    let body = source[start.upperBound...].prefix(600)
    #expect(body.contains("AppIconStyle.selected().showInDock()"))
    #expect(!body.contains("AppIconStyle.apply("))
}
