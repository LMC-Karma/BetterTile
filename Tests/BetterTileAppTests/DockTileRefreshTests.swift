import Foundation
import Testing
@testable import BetterTileApp

/// Not actor-isolated: `stopObserving` runs where the observation is released.
private final class FakeNotifications: @unchecked Sendable {
    var log: [String] = []
    var handlers: [Notification.Name: @MainActor () -> Void] = [:]

    func observe(_ name: Notification.Name, _ handler: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        log.append("observe \(name.rawValue)")
        handlers[name] = handler
        return name.rawValue as NSString
    }

    func stopObserving(_ observer: NSObjectProtocol) {
        let name = Notification.Name(observer as! NSString as String)
        log.append("stop \(name.rawValue)")
        handlers[name] = nil
    }
}

/// `Thread.isMainThread` is unavailable in an async context; this synchronous wrapper is not.
private func isOnMainThread() -> Bool { Thread.isMainThread }

private let changed = Notification.Name("com.lmckarma.BetterTile.appIconChanged")

@Test(.appTestApplication) @MainActor func dockTileRegistersForChangesBeforeTheFirstRead() {
    let notifications = FakeNotifications()
    var changeDuringFirstReadArrives = false
    var choice: String? = "AppIconIce"
    var refresh: DockTileRefresh?
    refresh = DockTileRefresh(
        read: {
            notifications.log.append("read")
            // The app saves a new choice while the plug-in reads the old one. The observer must
            // already exist, so this change causes a second read.
            if notifications.log.filter({ $0 == "read" }).count == 1 {
                changeDuringFirstReadArrives = notifications.handlers[changed] != nil
            }
            return choice
        },
        show: { notifications.log.append("show \($0 ?? "nil")"); return true },
        observe: notifications.observe,
        stopObserving: notifications.stopObserving
    )
    refresh?.follow(bundleIdentifier: "com.lmckarma.BetterTile")
    #expect(notifications.log == ["observe \(changed.rawValue)", "read", "show AppIconIce"])
    #expect(changeDuringFirstReadArrives)

    choice = "AppIcon"
    notifications.handlers[changed]?()
    #expect(notifications.log.suffix(2) == ["read", "show AppIcon"])
    refresh = nil
}

/// The app posts a change at each launch. An unchanged choice must not load an image or redraw.
@Test(.appTestApplication) @MainActor func dockTileRedrawsOnlyWhenTheChoiceChanges() {
    let notifications = FakeNotifications()
    var choice: String? = "AppIconIce"
    var shown: [String?] = []
    let refresh = DockTileRefresh(read: { choice }, show: { shown.append($0); return true },
                                  observe: notifications.observe, stopObserving: notifications.stopObserving)
    refresh.follow(bundleIdentifier: "com.lmckarma.BetterTile")
    notifications.handlers[changed]?()
    notifications.handlers[changed]?()
    #expect(shown == ["AppIconIce"])
    // No saved choice gives the tile back to the Dock once.
    choice = nil
    notifications.handlers[changed]?()
    notifications.handlers[changed]?()
    #expect(shown == ["AppIconIce", nil])
    choice = "AppIconDark"
    notifications.handlers[changed]?()
    #expect(shown == ["AppIconIce", nil, "AppIconDark"])
}

@Test(.appTestApplication) @MainActor func dockTileStopsFollowingWhenDetached() {
    let notifications = FakeNotifications()
    var shows = 0
    let refresh = DockTileRefresh(read: { "AppIconIce" }, show: { _ in shows += 1; return true },
                                  observe: notifications.observe, stopObserving: notifications.stopObserving)
    refresh.follow(bundleIdentifier: "com.lmckarma.BetterTile")
    // A new tile replaces the old observer instead of adding a second one, and gets its picture.
    refresh.follow(bundleIdentifier: "com.lmckarma.BetterTile")
    #expect(notifications.log == [
        "observe \(changed.rawValue)", "stop \(changed.rawValue)", "observe \(changed.rawValue)",
    ])
    refresh.follow(bundleIdentifier: nil)
    #expect(notifications.log.last == "stop \(changed.rawValue)")
    #expect(notifications.handlers.isEmpty)
    #expect(shows == 2)
}

/// A `DockTileRefresh` released without `stop()` still removes its observer.
@Test(.appTestApplication) @MainActor func dockTileRemovesItsObserverWhenReleasedWithoutStop() {
    let notifications = FakeNotifications()
    var refresh: DockTileRefresh? = DockTileRefresh(
        read: { "AppIconIce" }, show: { _ in true },
        observe: notifications.observe, stopObserving: notifications.stopObserving)
    refresh?.follow(bundleIdentifier: "com.lmckarma.BetterTile")
    #expect(notifications.handlers.count == 1)
    refresh = nil
    #expect(notifications.log.last == "stop \(changed.rawValue)")
    #expect(notifications.handlers.isEmpty)
}

/// The real observer moves the handler to the main thread.
@Test(.appTestApplication) func dockTileObserverRunsTheHandlerOnTheMainThread() async {
    let name = Notification.Name("com.lmckarma.BetterTile.tests.\(UUID().uuidString).appIconChanged")
    let ranOnMainThread = await withCheckedContinuation { continuation in
        Task { @MainActor in
            nonisolated(unsafe) var observer: NSObjectProtocol?
            observer = DockTileRefresh.observeDistributedNotification(name) {
                if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
                observer = nil
                continuation.resume(returning: isOnMainThread())
            }
            // Post from another thread: the handler must still run on the main thread.
            Task.detached {
                DistributedNotificationCenter.default().postNotificationName(
                    name, object: nil, userInfo: nil, deliverImmediately: true)
            }
        }
    }
    #expect(ranOnMainThread)
}

@Test(.appTestApplication) func dockTileEntryPointMovesWorkToTheMainQueue() async {
    // The Dock's helper may call the plug-in on any thread. The work must not trap and must run on
    // the main thread.
    let ranOnMainThread = await Task.detached {
        #expect(!isOnMainThread())
        return await withCheckedContinuation { continuation in
            DockTileRefresh.onMainQueue {
                continuation.resume(returning: isOnMainThread())
            }
        }
    }.value
    #expect(ranOnMainThread)
}

/// The Dock's helper hosts other apps' plug-ins too. Code that it runs has no trap.
///
/// An optimized build turns a force unwrap, an array index, an integer overflow or a failed
/// conversion into an inline trap instruction with no symbol. The release script refuses a
/// plug-in binary with any trap instruction; this source check finds those constructs earlier,
/// in every test run. The plug-in code has none of them, and no arithmetic at all.
@Test(.appTestApplication, arguments: [
    "Sources/BetterTileDockTile/BetterTileDockTilePlugIn.swift",
    "Sources/BetterTileApp/DockTileRefresh.swift",
    "Sources/BetterTileApp/AppIconStyle.swift",
])
func dockTilePlugInCodeHasNoTrap(path: String) throws {
    let found = trapProneConstructs(in: try plugInSource(path))
    #expect(found.isEmpty, "\(path) contains \(found)")
}

/// Code that can stop the process with a trap. Comments are ignored. String literals are not, so
/// an exclamation mark in a string also fails; the plug-in code has none.
private func trapProneConstructs(in source: String) -> [String] {
    let code = source.split(separator: "\n", omittingEmptySubsequences: false)
        .map(codeBeforeComment).joined(separator: "\n")
    let patterns: [(String, String)] = [
        ("force unwrap, implicitly unwrapped type, try! or as!", #"[A-Za-z0-9_)}>"\]]!(?!=)"#),
        ("isolation check", #"assumeIsolated"#),
        ("fatalError", #"fatalError"#),
        ("precondition", #"[Pp]recondition"#),
        ("assertion", #"\bassert"#),
        ("unsafe unwrap or cast", #"unsafelyUnwrapped|unsafeBitCast|unsafeDowncast"#),
        ("unowned reference", #"\bunowned\b"#),
        ("subscript", #"[A-Za-z0-9_)\]?]\["#),
        ("arithmetic", #"\s[-+*/%]=?\s"#),
        ("range", #"\.\.[.<]"#),
        ("integer conversion", #"\bU?Int(8|16|32|64)?\("#),
        ("removeFirst or removeLast", #"\.remove(First|Last)\("#),
    ]
    return patterns.compactMap { name, pattern in
        code.range(of: pattern, options: .regularExpression) == nil ? nil : name
    }
}

/// The part of a line before a `//` comment. A `//` inside a string literal, as in a URL, does
/// not start a comment. Each line is read on its own, which is enough for the plug-in code: it
/// has no multi-line string literal.
private func codeBeforeComment(_ line: Substring) -> Substring {
    var inString = false
    var escaped = false
    var previous: Character?
    for index in line.indices {
        let character = line[index]
        if inString {
            if escaped {
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                inString = false
            }
        } else if character == "\"" {
            inString = true
        } else if character == "/", previous == "/" {
            return line[..<line.index(before: index)]
        }
        previous = inString ? nil : character
    }
    return line
}

/// Codex's plug-in had a `dockTile` property. Its Objective-C setter is `setDockTile:`, the entry
/// point, and a call into it can recurse until the Dock's helper crashes (openai/codex#27776).
@Test(.appTestApplication) func dockTilePlugInHasNoDockTileProperty() throws {
    let source = try plugInSource("Sources/BetterTileDockTile/BetterTileDockTilePlugIn.swift")
    #expect(!source.contains("var dockTile"))
    #expect(!source.contains("let dockTile:"))
}

private func plugInSource(_ path: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
}
