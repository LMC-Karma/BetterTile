import AppKit
import Foundation
import Testing
@testable import BetterTileApp

/// Uses only a disposable app bundle. No installed app or live window is changed.
@Test(.appTestApplication, .enabled(if: ProcessInfo.processInfo.environment["BETTERTILE_TEST_FINDER_ICON"] == "1"))
@MainActor func finderIconChangesPreserveSignedContentsAndRestoreThePrimaryIcon() throws {
    let fileManager = FileManager.default
    let root = fileManager.temporaryDirectory.appendingPathComponent("BetterTile-Icon-\(UUID().uuidString)")
    defer { try? fileManager.removeItem(at: root) }
    let app = root.appendingPathComponent("Probe.app")
    let contents = app.appendingPathComponent("Contents")
    try fileManager.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
    try fileManager.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
    try fileManager.copyItem(atPath: "/usr/bin/true", toPath: contents.appendingPathComponent("MacOS/Probe").path)
    let info = [
        "CFBundleIdentifier": "com.lmckarma.BetterTile.icon-test",
        "CFBundleExecutable": "Probe",
        "CFBundlePackageType": "APPL",
    ]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))

    func codesign(_ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = arguments + [app.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        // Drain before waiting so diagnostics cannot fill the pipe.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
    func expectCodesignSuccess(_ arguments: [String]) throws {
        let result = try codesign(arguments)
        #expect(result.status == 0, "\(result.output)")
    }
    func signedContents() throws -> [String: Data] {
        let enumerator = try #require(fileManager.enumerator(at: contents, includingPropertiesForKeys: [.isRegularFileKey]))
        var files: [String: Data] = [:]
        for case let url as URL in enumerator {
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                files[url.path] = try Data(contentsOf: url)
            }
        }
        return files
    }
    func iconIsBlue() throws -> Bool {
        let image = NSWorkspace.shared.icon(forFile: app.path)
        let data = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: data))
        let color = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
        // Finder can lighten the source color when it renders the icon.
        // Identify the blue fixture by channel separation from the pale primary icon.
        return color.blueComponent - color.redComponent > 0.5
            && color.blueComponent - color.greenComponent > 0.2
    }

    try expectCodesignSuccess(["--force", "--sign", "-"])
    try expectCodesignSuccess(["--verify", "--deep", "--strict"])
    let originalContents = try signedContents()
    #expect(try !iconIsBlue())
    let blue = NSImage(size: NSSize(width: 128, height: 128), flipped: false) { rect in
        NSColor.systemBlue.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 24, yRadius: 24).fill()
        return true
    }
    #expect(AppIconStyle.classic.updateFinderIcon(at: app, loadImage: { _ in blue }))
    #expect(try iconIsBlue())
    #expect(try signedContents() == originalContents)
    try expectCodesignSuccess(["--verify", "--deep"])
    let strictOverride = try codesign(["--verify", "--deep", "--strict"])
    #expect(strictOverride.status != 0, "Strict verification must reject custom Finder metadata")
    #expect(strictOverride.output.contains("resource fork, Finder information, or similar detritus not allowed"),
            "\(strictOverride.output)")

    #expect(AppIconStyle.dark.updateFinderIcon(at: app))
    #expect(try !iconIsBlue())
    #expect(try signedContents() == originalContents)
    try expectCodesignSuccess(["--verify", "--deep", "--strict"])
}

/// Ghostty issue 13557 on a real, disposable bundle: a Finder icon set outside BetterTile after a
/// reset survives the next launches with `"dark"` saved, and `"dark"` stays saved while that icon
/// remains. Uses real `NSWorkspace.setIcon` and the real icon digest.
@Test(.appTestApplication, .enabled(if: ProcessInfo.processInfo.environment["BETTERTILE_TEST_FINDER_ICON"] == "1"))
@MainActor func finderIconSetOutsideBetterTileSurvivesResetAndRelaunch() throws {
    let fileManager = FileManager.default
    let root = try resolvedTemporaryDirectory().appendingPathComponent("BetterTile-Icon-\(UUID().uuidString)")
    defer { try? fileManager.removeItem(at: root) }
    let app = root.appendingPathComponent("Probe.app")
    let contents = app.appendingPathComponent("Contents")
    try fileManager.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: [
        "CFBundleIdentifier": "com.lmckarma.BetterTile.icon-test",
        "CFBundleExecutable": "Probe",
        "CFBundlePackageType": "APPL",
        "CFBundleVersion": "20",
    ], format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
    let bundle = try #require(Bundle(url: app))
    let defaults = MemoryDefaults()
    func square(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 128, height: 128), flipped: false) { rect in
            color.setFill()
            rect.fill()
            return true
        }
    }
    var dockSession = "S"
    func apply(_ style: AppIconStyle?) -> Bool {
        AppIconStyle.apply(style, defaults: defaults, finderIcon: .live(bundle: bundle),
                           currentDockSession: { dockSession },
                           updateFinder: { $0.updateFinderIcon(at: app, loadImage: { _ in square(.systemBlue) }) },
                           updateDock: { _ in }, notifyDockTile: {})
    }
    let iconFile = app.appendingPathComponent("Icon\r").path

    defaults.set("ice", forKey: AppIconStyle.defaultsKey)
    #expect(apply(.ice))
    #expect(fileManager.fileExists(atPath: iconFile))
    let record = try #require(AppIconStyle.FinderIconRecord(stored: defaults.object(forKey: AppIconStyle.finderIconRecordKey)))
    #expect(record.digest != nil)
    #expect(record.build == "20")

    // Reset to Default: the picker saves `"dark"`, and Dark removes BetterTile's own icon. The Dock
    // session may still hold Ice Blue, so `"dark"` stays until a launch in another Dock session.
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    #expect(apply(.dark))
    #expect(!fileManager.fileExists(atPath: iconFile))
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "dark")
    #expect(defaults.string(forKey: AppIconStyle.darkWaitsForDockKey) == "S")
    dockSession = "T"
    #expect(apply(nil))
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == nil)
    #expect(defaults.string(forKey: AppIconStyle.darkWaitsForDockKey) == nil)

    // The user sets an icon in Finder. An earlier version saved `"dark"`, then BetterTile launches
    // twice. The custom icon remains, so `"dark"` stays saved.
    #expect(NSWorkspace.shared.setIcon(square(.systemRed), forFile: app.path, options: []))
    let userDigest = AppIconStyle.FinderIconState.live(bundle: bundle).digest()
    #expect(userDigest != nil)
    defaults.set("dark", forKey: AppIconStyle.defaultsKey)
    #expect(apply(nil))
    #expect(apply(nil))
    #expect(AppIconStyle.FinderIconState.live(bundle: bundle).digest() == userDigest)
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "dark")
    #expect(defaults.string(forKey: AppIconStyle.darkWaitsForDockKey) == AppIconStyle.pendingDockSession)

    // An explicit Dark pick also leaves the user's icon and the saved `"dark"`.
    #expect(apply(.dark))
    #expect(AppIconStyle.FinderIconState.live(bundle: bundle).digest() == userDigest)
    #expect(defaults.string(forKey: AppIconStyle.defaultsKey) == "dark")

    // Ice over the user's icon, then the user's icon again: a launch keeps it, and Dark too.
    #expect(apply(.ice))
    #expect(AppIconStyle.FinderIconState.live(bundle: bundle).digest() != userDigest)
    #expect(NSWorkspace.shared.setIcon(square(.systemRed), forFile: app.path, options: []))
    let secondUserDigest = AppIconStyle.FinderIconState.live(bundle: bundle).digest()
    defaults.set("ice", forKey: AppIconStyle.defaultsKey)
    #expect(apply(nil))
    #expect(apply(.dark))
    #expect(AppIconStyle.FinderIconState.live(bundle: bundle).digest() == secondUserDigest)

    // The file check at another copy's path reads only whether `Icon\r` exists there. A path that
    // cannot be inspected is unknown, not absent.
    let state = AppIconStyle.FinderIconState.live(bundle: bundle)
    #expect(state.customIconAtPath(app.path) == .present)
    #expect(state.customIconAtPath(root.appendingPathComponent("Missing.app").path) == .absent)
    let locked = root.appendingPathComponent("Locked")
    try fileManager.createDirectory(at: locked.appendingPathComponent("Other.app"), withIntermediateDirectories: true)
    try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    defer { try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
    #expect(state.customIconAtPath(locked.appendingPathComponent("Other.app").path) == .unknown)
}
