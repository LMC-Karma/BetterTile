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
    let result = AppIconStyle.apply(defaults: defaults, updateFinder: { _ in
        Issue.record("A fresh install must preserve an external Finder icon")
        return false
    }, updateDock: { dockChoices.append($0) }, notifyDockTile: {})
    #expect(result)
    #expect(dockChoices == [.dark])
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == nil)
}

@Test(.appTestApplication, arguments: ["classic", "ice", "dark", "unknown-future-icon"])
@MainActor func launchReappliesASavedIconChoice(rawValue: String) {
    let defaults = MemoryDefaults()
    defaults.set(rawValue, forKey: AppIconStyle.defaultsKey)
    let expected = AppIconStyle(rawValue: rawValue) ?? .defaultStyle
    var operations: [String] = []
    let result = AppIconStyle.apply(defaults: defaults, updateFinder: { style in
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

@Test(.appTestApplication, arguments: AppIconStyle.allCases)
@MainActor func explicitIconSelectionUpdatesFinderWithoutASavedChoice(style: AppIconStyle) {
    let defaults = MemoryDefaults()
    var finderChoices: [AppIconStyle] = []
    var dockChoices: [AppIconStyle] = []
    let result = AppIconStyle.apply(style, defaults: defaults, updateFinder: {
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
    let result = AppIconStyle.apply(.ice, defaults: defaults, updateFinder: {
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
    AppIconStyle.apply(defaults: defaults, updateFinder: { _ in true }, updateDock: { _ in },
                       notifyDockTile: { notifications += 1 })
    #expect(notifications == 1)
}

@Test(.appTestApplication) func dockTileKeepsTheBundleIconWithoutASavedChoice() {
    #expect(AppIconStyle.dockTileResourceName(storedValue: nil) == nil)
}

@Test(.appTestApplication, arguments: ["classic", "ice", "dark", "unknown-future-icon"])
func dockTileDrawsTheSavedChoice(rawValue: String) {
    // A saved choice, the default Dark included, replaces a Dock picture that may be stale.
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
