import Foundation
import Testing
@testable import BetterTileApp

private struct ApplicationFilterFixture {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    @discardableResult
    func application(_ path: String, identifier: String, metadata: [String: Any] = [:]) throws -> URL {
        let url = root.appending(path: path)
        let contents = url.appending(path: "Contents")
        let executable = contents.appending(path: "MacOS/TestExecutable")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        var metadata = metadata
        metadata["CFBundleIdentifier"] = identifier
        metadata["CFBundleExecutable"] = "TestExecutable"
        try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        return url
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Suite(.appTestApplication)
struct ApplicationCatalogFilterTests {
    @Test func appCatalogListsOnlyForegroundApplications() throws {
        let fixture = ApplicationFilterFixture()
        defer { fixture.remove() }
        let cases: [(String, [String: Any], Bool)] = [
            ("normal", [:], true),
            ("agent-bool", ["LSUIElement": true], false),
            ("agent-number", ["LSUIElement": NSNumber(value: 1)], false),
            ("agent-string", ["LSUIElement": "1"], false),
            ("agent-true", ["LSUIElement": "TrUe"], false),
            ("agent-yes", ["LSUIElement": "yEs"], false),
            ("background-bool", ["LSBackgroundOnly": true], false),
            ("background-number", ["LSBackgroundOnly": NSNumber(value: 1)], false),
            ("background-string", ["LSBackgroundOnly": "YES"], false),
            ("background-true", ["LSBackgroundOnly": "TRUE"], false),
            ("background-one", ["LSBackgroundOnly": "1"], false),
            ("foreground-bool", ["LSUIElement": false], true),
            ("foreground-zero", ["LSUIElement": "0"], true),
            ("foreground-number", ["LSBackgroundOnly": NSNumber(value: 0)], true),
            ("foreground-false", ["LSBackgroundOnly": "false"], true),
            // Package type does not decide: Passwords on macOS 26 is an XPC! bundle with windows.
            ("xpc", ["CFBundlePackageType": "XPC!"], true),
            ("application", ["CFBundlePackageType": "APPL"], true),
        ]
        for (name, metadata, isListed) in cases {
            #expect(ApplicationCatalog.isListed(metadata) == isListed, "\(name)")
        }
        // The scan uses that rule.
        for (name, metadata, _) in cases where ["normal", "agent-bool", "background-string", "xpc"].contains(name) {
            try fixture.application("\(name).app", identifier: "test.\(name)", metadata: metadata)
        }
        #expect(Set(ApplicationCatalog.enumerate(directories: [fixture.root]).map(\.id)) == ["test.normal", "test.xpc"])
    }

    @Test func appCatalogSkipsHelperPathsAndKeepsUtilities() throws {
        let fixture = ApplicationFilterFixture()
        defer { fixture.remove() }
        let host = try fixture.application("Host.app", identifier: "test.host")
        try fixture.application("Host.app/Contents/Library/LoginItems/Agent.app", identifier: "test.nested")
        let paths = ["Vendor/Library/Helper.app", "Vendor/Helpers/X.app", "Vendor/contents/X.app",
                     "Vendor/FRAMEWORKS/X.app", "Vendor/PlugIns/X.app", "Vendor/XPCServices/X.app",
                     "Vendor/LoginItems/X.app", "Vendor/Container.APP/X.app"]
        for (index, path) in paths.enumerated() {
            try fixture.application(path, identifier: "test.helper.\(index)")
        }
        let terminal = try fixture.application("Utilities/Terminal Fixture.app", identifier: "test.terminal")
        let listed = ApplicationCatalog.enumerate(directories: [fixture.root])
        #expect(listed.map(\.id) == ["test.host", "test.terminal"])
        #expect(listed.map { $0.url.resolvingSymlinksInPath() } == [host, terminal].map { $0.resolvingSymlinksInPath() })
        // A scan root named Library is not an intermediate helper folder.
        #expect(ApplicationCatalog.enumerate(directories: [fixture.root.appending(path: "Vendor/Library")]).map(\.id)
                == ["test.helper.0"])
    }

    @Test @MainActor func recentApplicationsRecordsMostRecentFirstAndCapsAtEight() throws {
        let defaults = MemoryDefaults()
        let recent = RecentApplications(defaults: defaults)
        #expect(recent.bundleIdentifiers.isEmpty)
        for index in 0..<10 { recent.record("test.app.\(index)") }
        #expect(recent.bundleIdentifiers == (2..<10).reversed().map { "test.app.\($0)" })
        recent.record("  test.app.5\n")
        #expect(recent.bundleIdentifiers == ["test.app.5", "test.app.9", "test.app.8", "test.app.7", "test.app.6",
                                             "test.app.4", "test.app.3", "test.app.2"])
        let beforeInvalidRecords = recent.bundleIdentifiers
        recent.record(" \n ")
        recent.record(String(repeating: "x", count: 256))
        #expect(recent.bundleIdentifiers == beforeInvalidRecords)
        #expect(defaults.object(forKey: RecentApplications.defaultsKey) as? [String] == recent.bundleIdentifiers)
        #expect(RecentApplications(defaults: defaults).bundleIdentifiers == recent.bundleIdentifiers)
        recent.clear()
        #expect(recent.bundleIdentifiers.isEmpty)
        #expect(defaults.object(forKey: RecentApplications.defaultsKey) == nil)
    }

}
