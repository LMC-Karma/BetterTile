// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import ApplicationServices
import BetterTileCore
@testable import BetterTileMacOS
import Foundation
import Testing

@MainActor @Suite(.macOSTestApplication)
struct DockCompanionObserverTests {
    private typealias Observer = DockCompanionObserver

    @Test func idleMonitorRunsOnceAndRejectsRetiredCallbacks() {
        var listeners: [@MainActor () -> Void] = []
        var removals = 0
        var wakes = 0
        do {
            let observer = Observer()
            observer.observeMovement = { listen in
                listeners.append(listen)
                return { removals += 1 }
            }
            #expect(observer.wakeOnMovement { wakes += 1 })
            #expect(observer.wakeOnMovement { wakes += 10 })
            #expect(listeners.count == 1)
            listeners[0]()
            #expect(wakes == 1 && removals == 1)
            #expect(observer.wakeOnMovement { wakes += 10 })
            listeners[0]()
            #expect(wakes == 1 && removals == 1)
            #expect(observer.stopWaitingForMovement())
            listeners[1]()
            #expect(!observer.stopWaitingForMovement())
            #expect(wakes == 1 && removals == 2)
            observer.observeMovement = { _ in nil }
            #expect(!observer.wakeOnMovement { wakes += 100 })
            observer.observeMovement = { _ in { removals += 1 } }
            #expect(observer.wakeOnMovement { wakes += 100 })
        }
        #expect(removals == 3)
    }

    /// Strings stand in for AX elements. AXValueCreate only wraps local point and size data.
    private final class Dock {
        var screens = [BTRect(x: 0, y: 0, width: 1440, height: 900)]
        var frame = BTRect(x: 200, y: 818, width: 1040, height: 72)
        var children: [NSString] = ["list"]
        var hit: NSString? = "tile"
        var tile: BTRect?
        var role = kAXDockItemRole
        var subrole = kAXApplicationDockItemSubrole
        var parent = "list"
        var url: URL? = URL(fileURLWithPath: "/Applications/Example.app")
        var current = true
        var hits: [BTPoint] = []
        var urls: [URL] = []
        var reads = 0

        func attributes(_ element: NSString, _ names: [String]) -> [Any]? {
            reads += 1
            switch element {
            case "list":
                var point = CGPoint(x: frame.minX, y: frame.minY)
                var size = CGSize(width: frame.size.width, height: frame.size.height)
                return [kAXListRole, AXValueCreate(.cgPoint, &point)!, AXValueCreate(.cgSize, &size)!]
            case "menu": return [kAXMenuRole, NSNull(), NSNull()]
            case "malformed": return [kAXListRole, NSNull(), "invalid"]
            case "tile":
                if names.first == kAXURLAttribute {
                    guard let url else { return nil }
                    guard let tile else { return [url, NSNull(), NSNull()] }
                    var point = CGPoint(x: tile.minX, y: tile.minY)
                    var size = CGSize(width: tile.size.width, height: tile.size.height)
                    return [url, AXValueCreate(.cgPoint, &point)!, AXValueCreate(.cgSize, &size)!]
                }
                return [role, subrole, parent]
            default: return nil
            }
        }

        @MainActor func sample(_ pointer: BTPoint? = nil, tracking: BTRect? = nil) -> Observer.Sample? {
            Observer.read(
                pointer: pointer, screens: screens, children: children, tracking: tracking, attributes: attributes,
                hitTest: { self.hits.append($0); return self.hit },
                bundleID: { self.urls.append($0); return "org.example.App" },
                isCurrent: { self.current }
            )
        }
    }

    @Test func aClickedDrawerFollowsOnlyThePreviouslyVisibleDockOffscreen() {
        let dock = Dock()
        for (shown, hidden) in [
            (dock.frame, BTRect(x: 200, y: 900, width: 1040, height: 72)),
            (.init(x: 8, y: 130, width: 70, height: 600), .init(x: -70, y: 130, width: 70, height: 600)),
            (.init(x: 1362, y: 130, width: 70, height: 600), .init(x: 1440, y: 130, width: 70, height: 600))
        ] {
            dock.frame = hidden
            #expect(dock.sample() == nil)
            #expect(dock.sample(hidden.center, tracking: shown)?.isHiding == true)
            #expect(dock.hits.isEmpty)
            dock.current = false
            #expect(dock.sample(tracking: shown) == nil)
            dock.current = true
            dock.frame.size.width += 10
            #expect(dock.sample(tracking: shown) == nil)
            dock.frame = shown
            #expect(dock.sample(tracking: shown)?.isHiding == false)
        }
        let shown = dock.frame
        dock.frame.origin.x += 44
        #expect(dock.sample(tracking: shown)?.isHiding == true)
        dock.screens = []
        #expect(dock.sample(tracking: shown) == nil)
    }

    @Test func readsOnlyTheApplicationUnderThePointerInTopLeftPoints() {
        let dock = Dock()
        dock.screens.append(BTRect(x: -1440, y: -200, width: 1440, height: 900))
        dock.frame = BTRect(x: -1430, y: -100, width: 72, height: 600)
        let point = dock.frame.center
        #expect(dock.sample(point) == Observer.Sample(dock: dock.frame, hoveredBundleID: "org.example.App"))
        #expect(dock.hits == [point])
        #expect(dock.urls == [dock.url!])
        #expect(dock.reads == 3)
    }

    @Test func readsOnlyTheHitTileAndUsesThePointerIfItsFrameWentStale() throws {
        let dock = Dock()
        let tile = BTRect(x: 550, y: 798, width: 90, height: 90)
        dock.tile = tile
        let pointer = BTPoint(x: 559, y: 830)
        #expect(dock.sample(pointer)?.hoveredFrame == tile)
        #expect(dock.reads == 3)
        for invalid in [tile.offsetBy(dx: 120, dy: 0), BTRect(x: 500, y: 750, width: 140, height: 400),
                        BTRect(x: 520, y: 790, width: .nan, height: 84)] {
            dock.tile = invalid
            let sample = try #require(dock.sample(pointer))
            #expect(sample.hoveredBundleID == "org.example.App")
            #expect(sample.hoveredFrame == nil)
        }
    }

    @Test func skipsHitTestingOutsideTheListAndClearsHoverOnBackground() {
        let dock = Dock()
        let idle = Observer.Sample(dock: dock.frame, hoveredBundleID: nil)
        #expect(dock.sample() == idle)
        #expect(dock.sample(BTPoint(x: 100, y: 100)) == idle)
        #expect(dock.hits.isEmpty)
        dock.hit = "list"
        #expect(dock.sample(dock.frame.center) == idle)
        dock.hit = "tile"
        dock.subrole = kAXMinimizedWindowDockItemSubrole
        #expect(dock.sample(dock.frame.center) == idle)
        #expect(dock.urls.isEmpty)
    }

    @Test func rejectsHiddenAndMalformedFramesBeforeHitTesting() {
        let dock = Dock()
        dock.screens.append(BTRect(x: 0, y: 900, width: 1440, height: 900))
        dock.screens.append(BTRect(x: -1440, y: 0, width: 1440, height: 900))
        for frame in [
            BTRect(x: 200, y: 900, width: 1040, height: 72),
            BTRect(x: -72, y: 200, width: 72, height: 500),
            BTRect(x: 200, y: 880, width: 1040, height: 72),
            BTRect(x: 200, y: 818, width: 0, height: 72),
            BTRect(x: 200, y: 818, width: 1040, height: -1),
            BTRect(x: .nan, y: 818, width: 1040, height: 72),
            BTRect(x: 200, y: 818, width: .infinity, height: 72)
        ] {
            dock.frame = frame
            #expect(dock.sample(frame.center) == nil)
        }
        #expect(dock.hits.isEmpty)
    }

    @Test func refusesAnIncompleteTreeOrMenuAndBoundsChildReads() {
        let dock = Dock()
        dock.children = Array(repeating: "list", count: 5)
        #expect(dock.sample() == nil)
        #expect(dock.reads == 0)
        for children: [NSString] in [[], ["list", "list"], ["list", "menu"], ["list", "error"], ["malformed"]] {
            dock.children = children
            #expect(dock.sample() == nil)
        }
    }

    @Test func refusesMenuSeparatorAndUnrelatedItemsWithoutReadingTheirURLs() {
        let dock = Dock()
        dock.role = kAXMenuItemRole
        #expect(dock.sample(dock.frame.center) == nil)
        dock.role = kAXDockItemRole
        dock.subrole = kAXSeparatorDockItemSubrole
        #expect(dock.sample(dock.frame.center) == nil)
        dock.subrole = kAXApplicationDockItemSubrole
        dock.parent = "different list"
        #expect(dock.sample(dock.frame.center) == nil)
        #expect(dock.urls.isEmpty)
        #expect(dock.reads == 6)
    }

    @Test func rejectsMissingAndNonApplicationURLs() {
        let dock = Dock()
        for url in [nil, URL(string: "https://example.org/Example.app"),
                    URL(string: "file://example.org/Example.app"), URL(fileURLWithPath: "/tmp/Example.txt")] {
            dock.url = url
            #expect(dock.sample(dock.frame.center) == nil)
        }
        #expect(dock.urls.isEmpty)
    }

    @Test func dropsTheWholeSampleAfterHitTestFailureOrDockRelaunch() {
        let dock = Dock()
        #expect(dock.sample(dock.frame.center) != nil)
        dock.hit = nil
        #expect(dock.sample(dock.frame.center) == nil)
        dock.hit = "tile"
        dock.current = false
        #expect(dock.sample(dock.frame.center) == nil)
        #expect(dock.sample() == nil)
    }
}
