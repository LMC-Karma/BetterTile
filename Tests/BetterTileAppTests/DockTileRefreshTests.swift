import Foundation
import Testing
@testable import BetterTileApp

@MainActor private final class FakeNotifications {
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
    var refresh: DockTileRefresh?
    refresh = DockTileRefresh(
        redraw: {
            notifications.log.append("redraw")
            // The app saves a new choice while the plug-in reads the old one. The observer must
            // already exist, so this change causes a second read.
            if notifications.log.filter({ $0 == "redraw" }).count == 1 {
                changeDuringFirstReadArrives = notifications.handlers[changed] != nil
            }
        },
        observe: notifications.observe,
        stopObserving: notifications.stopObserving
    )
    refresh?.follow(bundleIdentifier: "com.lmckarma.BetterTile")
    #expect(notifications.log == ["observe \(changed.rawValue)", "redraw"])
    #expect(changeDuringFirstReadArrives)

    notifications.handlers[changed]?()
    #expect(notifications.log.last == "redraw")
    #expect(notifications.log.filter { $0 == "redraw" }.count == 2)
    refresh = nil
}

@Test(.appTestApplication) @MainActor func dockTileStopsFollowingWhenDetached() {
    let notifications = FakeNotifications()
    var redraws = 0
    let refresh = DockTileRefresh(redraw: { redraws += 1 }, observe: notifications.observe,
                                  stopObserving: notifications.stopObserving)
    refresh.follow(bundleIdentifier: "com.lmckarma.BetterTile")
    // A new tile replaces the old observer instead of adding a second one.
    refresh.follow(bundleIdentifier: "com.lmckarma.BetterTile")
    #expect(notifications.log == [
        "observe \(changed.rawValue)", "stop \(changed.rawValue)", "observe \(changed.rawValue)",
    ])
    refresh.follow(bundleIdentifier: nil)
    #expect(notifications.log.last == "stop \(changed.rawValue)")
    #expect(notifications.handlers.isEmpty)
    #expect(redraws == 2)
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
    var enqueued: [@Sendable () -> Void] = []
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
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let source = try String(contentsOf: root.appendingPathComponent("Sources/BetterTileDockTile/BetterTileDockTilePlugIn.swift"), encoding: .utf8)
    #expect(source.contains("nonisolated func setDockTile(_ dockTile: NSDockTile?)"))
    #expect(source.contains("DockTileRefresh.onMainQueue"))
    #expect(!source.contains("@preconcurrency"))
    #expect(!source.contains("@MainActor\nfinal class"))
}
