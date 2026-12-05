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
    let result = AppIconStyle.apply(defaults: defaults, finderIcon: FakeFinderIcon(digest: "user").state, updateFinder: { _ in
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
    let result = AppIconStyle.apply(defaults: defaults, finderIcon: FakeFinderIcon().state, updateFinder: { style in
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
    let result = AppIconStyle.apply(defaults: defaults, finderIcon: finder.state, updateFinder: { _ in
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
    let result = AppIconStyle.apply(style, defaults: defaults, finderIcon: finder.state, updateFinder: {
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
    let result = AppIconStyle.apply(.ice, defaults: defaults, finderIcon: FakeFinderIcon().state, updateFinder: {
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
            if name != "AppIconDebug" {
                #expect(badgeIndex == 0, "The Debug badge must be above the opaque panes")
            }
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
    AppIconStyle.apply(defaults: defaults, finderIcon: FakeFinderIcon().state, updateFinder: { _ in true }, updateDock: { _ in },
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
    var writes: [AppIconStyle] = []
    var succeeds = true
    /// The number of `hasCustomIcon` file checks.
    var fileChecks = 0
    /// The number of icon data reads.
    var digestReads = 0

    init(digest: String? = nil) { self.digest = digest }

    var state: AppIconStyle.FinderIconState {
        AppIconStyle.FinderIconState(path: path, build: build,
                                     hasCustomIcon: { self.fileChecks += 1; return self.digest != nil },
                                     digest: { self.digestReads += 1; return self.readable ? self.digest : nil })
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
        AppIconStyle.apply(style, defaults: defaults, finderIcon: state, updateFinder: update,
                           updateDock: { _ in }, notifyDockTile: {})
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
    // The clear succeeded this time and no icon remains, so Dark is no longer saved.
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

/// Copy A wrote Ice Blue; copy B picks Dark. Dark is not saved, so A's next launch has no saved
/// choice. The record of A's icon still runs the Finder step there, so A's icon goes too.
@Test(.appTestApplication) @MainActor func anotherCopysRecordRunsTheFinderStepWithoutASavedChoice() {
    let defaults = MemoryDefaults()
    let copyA = FakeFinderIcon()
    defaults.set("ice", forKey: AppIconStyle.defaultsKey)
    #expect(copyA.apply(.ice, defaults: defaults))
    let copyB = FakeFinderIcon()
    copyB.path = "/Users/me/Applications/BetterTile.app"
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    #expect(copyB.apply(.dark, defaults: defaults))
    #expect(copyB.writes.isEmpty)
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == nil)
    #expect(record(in: defaults)?.path == copyA.path)

    #expect(copyA.apply(defaults: defaults))
    #expect(copyA.writes == [.ice, .dark])
    #expect(copyA.digest == nil)
    #expect(record(in: defaults) == nil)
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == nil)
}

/// Defaults after Dark was applied in another copy: no saved choice, and the record of this copy's
/// Ice Blue icon. `prepare` then changes this copy's icon before its launch.
@MainActor private func launchWithARecordAndNoSavedChoice(
    _ prepare: (FakeFinderIcon) -> Void
) -> (finder: FakeFinderIcon, defaults: MemoryDefaults, result: Bool) {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.apply(.ice, defaults: defaults)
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

@Test(.appTestApplication) @MainActor func launchWithARecordAndNoSavedChoiceKeepsTheRecordWhenTheClearFails() {
    let (finder, defaults, result) = launchWithARecordAndNoSavedChoice { $0.succeeds = false }
    #expect(!result)
    #expect(finder.writes == [.ice, .dark])
    #expect(finder.digest == "betterTile-ice")
    #expect(record(in: defaults)?.digest == "betterTile-ice")
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == nil)
}

/// A launch with no saved choice and no record is the common case after Dark. It skips the Finder
/// step and does no file check.
@Test(.appTestApplication) @MainActor func launchWithoutASavedChoiceOrARecordDoesNoFileCheck() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon(digest: "user")
    var notifications = 0
    let result = AppIconStyle.apply(defaults: defaults, finderIcon: finder.state, updateFinder: finder.update,
                                    updateDock: { _ in }, notifyDockTile: { notifications += 1 })
    #expect(result)
    #expect(finder.writes.isEmpty)
    #expect(finder.fileChecks == 0)
    #expect(finder.digestReads == 0)
    #expect(notifications == 1)
}

// MARK: Saved Dark choice

/// The rule for every saved value, Finder result and custom icon state. Only the applied Dark with
/// exactly `"dark"` saved, a successful Finder step, and no custom icon removes the saved choice.
@Test(.appTestApplication, arguments: ["dark", "classic", "ice", "future-icon", nil] as [String?])
@MainActor func keepsSavedChoiceRule(storedValue: String?) {
    for selected in AppIconStyle.allCases {
        for finderUpdated in [false, true] {
            for hasCustomIcon in [false, true] {
                var checks = 0
                let keeps = AppIconStyle.keepsSavedChoice(
                    selected: selected, storedValue: storedValue, finderUpdated: finderUpdated,
                    hasCustomIcon: { checks += 1; return hasCustomIcon }
                )
                let removes = selected == .dark && storedValue == "dark" && finderUpdated && !hasCustomIcon
                #expect(keeps == !removes, "\(selected) \(String(describing: storedValue)) \(finderUpdated) \(hasCustomIcon)")
                // The file check runs last, only when every other condition holds.
                let checked = selected == .dark && storedValue == "dark" && finderUpdated
                #expect(checks == (checked ? 1 : 0))
            }
        }
    }
}

/// A Dark pick writes `"dark"` first, then applies it. With no custom icon, apply removes the
/// saved choice before it tells the Dock tile plug-in, so the plug-in reads no choice and hands the
/// tile to the Dock.
@Test(.appTestApplication, arguments: [AppIconStyle.dark, nil])
@MainActor func darkWithoutACustomIconRemovesTheSavedChoiceBeforeTheDockTileNotification(style: AppIconStyle?) {
    let defaults = MemoryDefaults()
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    let finder = FakeFinderIcon()
    var operations: [String] = []
    let result = AppIconStyle.apply(style, defaults: defaults, finderIcon: finder.state, updateFinder: finder.update,
                                    updateDock: { _ in operations.append("Dock") },
                                    notifyDockTile: {
                                        let saved = defaults.string(forKey: AppIconStyle.defaultsKey) ?? "none"
                                        operations.append("Dock tile: \(saved)")
                                    })
    #expect(result)
    #expect(operations == ["Dock", "Dock tile: none"])
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == nil)
    #expect(AppIconStyle.selected(in: defaults) == .dark)
    #expect(AppIconStyle.dockTileResourceName(storedValue: defaults.string(forKey: AppIconStyle.defaultsKey)) == nil)
}

/// Dark removes BetterTile's own icon and then the saved choice, in the same apply.
@Test(.appTestApplication) @MainActor func darkClearsBetterTilesIconAndThenTheSavedChoice() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    defaults.set("ice", forKey: AppIconStyle.defaultsKey)
    finder.apply(.ice, defaults: defaults)
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    #expect(finder.apply(.dark, defaults: defaults))
    #expect(finder.writes == [.ice, .dark])
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == nil)
}

/// A failed clear keeps `"dark"`, also when no custom icon remains afterwards (for example a
/// partial removal). Only the Finder result keeps the choice here.
@Test(.appTestApplication) @MainActor func aFailedClearKeepsTheSavedDarkChoice() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.apply(.ice, defaults: defaults)
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    let result = AppIconStyle.apply(.dark, defaults: defaults, finderIcon: finder.state,
                                    updateFinder: { _ in finder.digest = nil; return false },
                                    updateDock: { _ in }, notifyDockTile: {})
    #expect(!result)
    #expect(finder.digest == nil)
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "dark")
}

/// While a failed clear leaves BetterTile's icon in place, each launch tries again and keeps
/// `"dark"`.
@Test(.appTestApplication) @MainActor func aFailedClearKeepsTheSavedDarkChoiceAcrossLaunches() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.apply(.ice, defaults: defaults)
    finder.succeeds = false
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    #expect(!finder.apply(.dark, defaults: defaults))
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "dark")
    #expect(!finder.apply(defaults: defaults))
    #expect(finder.writes == [.ice, .dark, .dark])
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "dark")
}

@Test(.appTestApplication) @MainActor func savedDarkStaysWhileBetterTilesIconCannotBeRead() {
    let defaults = MemoryDefaults()
    let finder = FakeFinderIcon()
    finder.apply(.ice, defaults: defaults)
    finder.readable = false
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    #expect(finder.apply(.dark, defaults: defaults))
    #expect(finder.apply(defaults: defaults))
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "dark")
    #expect(record(in: defaults) != nil)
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
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == style.rawValue)
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    let iconless = FakeFinderIcon()
    let result = AppIconStyle.apply(style, defaults: defaults, finderIcon: iconless.state,
                                    updateFinder: { _ in true }, updateDock: { _ in }, notifyDockTile: {})
    #expect(result)
    #expect(iconless.digest == nil)
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "dark")
}

/// A newer version may save a choice this version does not know. It shows Dark but stays saved.
@Test(.appTestApplication) @MainActor func launchKeepsAnUnknownSavedChoice() {
    let defaults = MemoryDefaults()
    defaults.set("future-icon", forKey: AppIconStyle.defaultsKey)
    let finder = FakeFinderIcon()
    #expect(finder.apply(defaults: defaults))
    #expect(finder.writes.isEmpty)
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "future-icon")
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
