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

/// A picture that could not be loaded (for example while an update replaces the bundle) is not
/// remembered as shown, so the next change notification tries again.
@Test(.appTestApplication) @MainActor func dockTileRetriesAPictureThatFailedToLoad() {
    let notifications = FakeNotifications()
    var loads = 0
    var loadable = false
    let refresh = DockTileRefresh(read: { "AppIconIce" }, show: { _ in loads += 1; return loadable },
                                  observe: notifications.observe, stopObserving: notifications.stopObserving)
    refresh.follow(bundleIdentifier: "com.lmckarma.BetterTile")
    #expect(loads == 1)
    loadable = true
    notifications.handlers[changed]?()
    #expect(loads == 2)
    // Drawn now: the same choice again costs nothing.
    notifications.handlers[changed]?()
    #expect(loads == 2)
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

@Test(.appTestApplication) @MainActor func dockTileEntryPointDefersWorkCalledOnTheMainThread() {
    var enqueued: [@MainActor @Sendable () -> Void] = []
    var ran = false
    DockTileRefresh.onMainQueue(enqueue: { enqueued.append($0) }) { ran = true }
    // Even on the main thread the work waits for the main queue; nothing checks isolation inline.
    #expect(!ran)
    #expect(enqueued.count == 1)
    enqueued.first?()
    #expect(ran)
}

/// The plug-in class has no actor isolation of its own, so the helper's call cannot trap.
@Test(.appTestApplication) func dockTilePlugInEntryPointIsNonisolated() throws {
    let source = try plugInSource("Sources/BetterTileDockTile/BetterTileDockTilePlugIn.swift")
    #expect(source.contains("nonisolated func setDockTile(_ dockTile: NSDockTile?)"))
    #expect(source.contains("DockTileRefresh.onMainQueue"))
    #expect(!source.contains("@preconcurrency"))
    #expect(!source.contains("@MainActor\nfinal class"))
    // The same tile again does nothing, so a call from the Dock cannot start a redraw loop.
    #expect(source.contains("if let dockTile, dockTile === tile { return }"))
}

/// The Dock's helper hosts other apps' plug-ins too. Code that it runs has no trap.
@Test(.appTestApplication, arguments: [
    "Sources/BetterTileDockTile/BetterTileDockTilePlugIn.swift",
    "Sources/BetterTileApp/DockTileRefresh.swift",
    "Sources/BetterTileApp/AppIconStyle.swift",
])
func dockTilePlugInCodeHasNoTrap(path: String) throws {
    let code = try plugInSource(path)
        .split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
    for trap in ["assumeIsolated", "fatalError", "precondition", "assert", "try!", "as!", "!.", "![", "!)", "unowned"] {
        #expect(!code.contains(trap), "\(path) contains \(trap)")
    }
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
