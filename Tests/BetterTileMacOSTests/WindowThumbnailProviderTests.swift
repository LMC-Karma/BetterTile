import ApplicationServices
import BetterTileCore
import CoreGraphics
import Foundation
import ScreenCaptureKit
import Testing
@testable import BetterTileMacOS

@MainActor @Suite(.macOSTestApplication)
struct WindowThumbnailProviderTests {
    private typealias Target = WindowThumbnailProvider.Target
    private typealias Window = WindowThumbnailProvider.Window

    private func target(_ number: UInt32, pid: Int32 = 100_000, bundle: String = "test.app") -> Target {
        Target(number: number, pid: pid, bundleID: bundle)
    }

    @MainActor private final class Fake {
        var allowed = true
        var queries = 0
        var captures: [Target] = []
        var received: [Target] = []
        var onQuery: () throws -> Void = {}
        var onCapture: @MainActor (Target, SCStreamConfiguration) async throws -> Void = { _, _ in }

        func window(_ target: Target, layer: Int = 0, onScreen: Bool = true,
                    size: CGSize = CGSize(width: 1200, height: 600)) -> Window {
            Window(target: target, layer: layer, isOnScreen: onScreen, size: size) { configuration in
                self.captures.append(target)
                try await self.onCapture(target, configuration)
                let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                        bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                return try #require(context?.makeImage())
            }
        }

        func run(_ targets: [Target], windows: [Window]) async {
            let provider = WindowThumbnailProvider(hasAccess: { self.allowed }) { _ in
                self.queries += 1
                try self.onQuery()
                return windows
            }
            await provider.images(for: targets) { target, _ in self.received.append(target) }
        }
    }

    @Test func fullSizeContentWithHiddenTitleKeepsTheTopOfThePicture() {
        // Stand-in AX references only. No access to live applications.
        let close = AXUIElementCreateApplication(3)
        let title = AXUIElementCreateApplication(4)
        let absent = NSNull()
        #expect(AccessibilityWindowSystem.titledCloseButton([close, title]) === close)
        #expect(AccessibilityWindowSystem.titledCloseButton([close, absent]) == nil)
        #expect(AccessibilityWindowSystem.titledCloseButton([absent, title]) == nil)
        #expect(AccessibilityWindowSystem.titledCloseButton([close]) == nil)
    }

    @Test func onlyStandardTitleBarsAreRemovedFromDockPictures() throws {
        let window = CGRect(x: -620, y: -32, width: 490, height: 308)
        let close = CGRect(x: -611, y: -23, width: 14, height: 14)
        func inset(_ button: CGRect, height: CGFloat = 32) -> CGFloat {
            AccessibilityWindowSystem.dockTitleBarHeight(frame: window, close: button, standard: height)
        }
        #expect(inset(close) == 32)
        #expect(inset(close.offsetBy(dx: 0, dy: -2), height: 28) == 28)
        #expect(inset(close.offsetBy(dx: 0, dy: 10)) == 0)
        #expect(inset(close.offsetBy(dx: 64, dy: 0)) == 0)
        #expect(inset(.zero) == 0)
        #expect(inset(close, height: .nan) == 0)
        #expect(AccessibilityWindowSystem.dockTitleBarHeight(
            frame: CGRect(x: -620, y: -32, width: 490, height: 82), close: close, standard: 32) == 0)

        let context = try #require(CGContext(data: nil, width: 350, height: 220, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let original = try #require(context.makeImage())
        let content = WindowThumbnailProvider.content(of: original, height: window.height, inset: 32)
        #expect(content.width == 350 && content.height == 197)
        for invalid: CGFloat in [.nan, -1, 0, 1000] {
            #expect(WindowThumbnailProvider.content(of: original, height: window.height, inset: invalid) === original)
        }
    }

    @Test func denialDuringTitleBarMeasurementDiscardsTheImage() async {
        let fake = Fake()
        let selected = target(1)
        let provider = WindowThumbnailProvider(hasAccess: { fake.allowed }) { _ in [fake.window(selected)] }
        var measurements = 0
        await provider.images(for: [selected], shouldCapture: { _ in true }, titleBarHeight: { target, _ in
            #expect(target == selected)
            measurements += 1
            fake.allowed = false
            await Task.yield()
            return 32
        }, receive: { target, _ in fake.received.append(target) })
        #expect(measurements == 1)
        #expect(fake.received.isEmpty)
    }

    @Test(arguments: [1, 2, 3])
    func cancellationDuringPermissionLookupStopsAtEachBoundary(cancelAt: Int) async {
        let fake = Fake()
        let candidate = target(1)
        var checks = 0
        let provider = WindowThumbnailProvider(hasAccess: {
            checks += 1
            if checks == cancelAt {
                withUnsafeCurrentTask { $0?.cancel() }
                await Task.yield()
            }
            return true
        }) { _ in
            fake.queries += 1
            return [fake.window(candidate)]
        }
        await Task {
            await provider.images(for: [candidate]) { target, _ in fake.received.append(target) }
        }.value
        #expect(checks == cancelAt)
        #expect(fake.queries == (cancelAt > 1 ? 1 : 0))
        #expect(fake.captures.count == (cancelAt > 2 ? 1 : 0))
        #expect(fake.received.isEmpty)
    }

    @Test func skipsEnumerationWithoutAccessOrValidTargets() async {
        let fake = Fake()
        await fake.run([], windows: [])
        await fake.run([target(0), target(1, pid: getpid()), target(2, pid: 0), target(3, bundle: "")], windows: [])
        let cancelled = Task { await fake.run([target(1)], windows: [fake.window(target(1))]) }
        cancelled.cancel()
        await cancelled.value
        fake.allowed = false
        await fake.run([target(1)], windows: [fake.window(target(1))])
        #expect(fake.queries == 0)
        #expect(fake.captures.isEmpty)
    }

    @Test func matchesOnlyRequestedVisibleNormalWindowsWithTheSameOwner() async {
        let fake = Fake()
        let targets = (1...7).map { target($0) }
        await fake.run(targets + [target(1)], windows: [
            fake.window(target(2, pid: 123)),
            fake.window(target(3, bundle: "different.app")),
            fake.window(target(4), layer: 1),
            fake.window(target(5), onScreen: false),
            fake.window(target(6), size: .zero),
            // Window 7 is missing. Window 8 was never requested.
            fake.window(target(8)),
            fake.window(target(1)),
        ])
        #expect(fake.queries == 1)
        #expect(fake.captures == [target(1)])
        #expect(fake.received == [target(1)])
    }

    @Test func otherDesktopCapturesRequireExplicitScopeAndMatchingVisibility() async {
        let fake = Fake()
        let remote = Target(number: 9, pid: 100_000, bundleID: "test.app", otherDesktop: .init(rawValue: 12))
        let local = target(7)
        let stale = Target(number: 8, pid: remote.pid, bundleID: remote.bundleID, otherDesktop: remote.otherDesktop)
        let provider = WindowThumbnailProvider(hasAccess: { true }) { _ in
            [fake.window(remote, onScreen: false), fake.window(stale), fake.window(local, onScreen: false),
             fake.window(self.target(19), onScreen: false)]
        }
        await provider.images(for: [local, stale, remote], shouldCapture: { _ in true }) { item, _ in
            fake.received.append(item)
        }
        #expect(fake.captures == [remote])
        #expect(fake.received == [remote])
    }

    @Test func skipsRowsThatLeaveDuringEnumerationOrEarlierScreenshots() async {
        let fake = Fake()
        let targets = (1...5).map { target($0) }
        var visible = Set(targets)
        let provider = WindowThumbnailProvider(hasAccess: { true }) { _ in
            visible.remove(targets[0])
            return targets.map { fake.window($0) }
        }
        fake.onCapture = { _, _ in
            visible.remove(targets[3])
        }
        await provider.images(for: targets, shouldCapture: { visible.contains($0) }) { target, _ in
            fake.received.append(target)
        }
        #expect(Set(fake.captures) == Set([targets[1], targets[2], targets[4]]))
        #expect(Set(fake.received) == Set(fake.captures))
    }

    @Test func fitsOneWindowWithoutCursorChildWindowsOrAudio() async {
        let fake = Fake()
        fake.onCapture = { target, configuration in
            #expect(configuration.width == (target.number == 1 ? 360 : 110))
            #expect(configuration.height == (target.number == 1 ? 180 : 220))
            #expect(configuration.preservesAspectRatio)
            #expect(configuration.ignoreShadowsSingleWindow)
            #expect(!configuration.includeChildWindows)
            #expect(!configuration.showsCursor)
            #expect(!configuration.showMouseClicks)
            #expect(!configuration.capturesAudio)
            #expect(!configuration.captureMicrophone)
        }
        await fake.run([target(1), target(2)], windows: [
            fake.window(target(1)),
            fake.window(target(2), size: CGSize(width: 500, height: 1000)),
        ])
        #expect(fake.received.count == 2)
    }

    @Test func oneQueryFeedsAtMostTwelveCapturesAndTwoWorkers() async {
        let fake = Fake()
        let targets = (1...15).map { target($0) }
        var inFlight = 0
        var peak = 0
        var first: CheckedContinuation<Void, Never>?
        fake.onCapture = { target, _ in
            inFlight += 1
            peak = max(peak, inFlight)
            if target.number == 1 {
                await withCheckedContinuation { first = $0 }
            } else {
                first?.resume()
                first = nil
                await Task.yield()
            }
            inFlight -= 1
        }
        await fake.run(targets, windows: targets.reversed().map { fake.window($0) })
        #expect(fake.queries == 1)
        #expect(peak == 2)
        #expect(fake.captures.count == 12)
        #expect(Set(fake.received) == Set(targets.prefix(12)))
    }

    @Test func failedQueryStopsAndFailedScreenshotSkipsOnlyItsWindow() async {
        let fake = Fake()
        let targets = [target(1), target(2)]
        let windows = targets.map { fake.window($0) }
        fake.onQuery = { throw CocoaError(.fileReadUnknown) }
        await fake.run(targets, windows: windows)
        #expect(fake.captures.isEmpty)
        fake.onQuery = {}
        fake.onCapture = { target, _ in
            if target.number == 1 { throw CocoaError(.fileReadUnknown) }
        }
        await fake.run(targets, windows: windows)
        #expect(fake.queries == 2)
        #expect(fake.received == [target(2)])
    }

    @Test(arguments: [false, true])
    func cancellationOrRevocationDuringQueryPreventsCapture(cancel: Bool) async {
        let fake = Fake()
        let batch = Task { await fake.run([target(1)], windows: [fake.window(target(1))]) }
        fake.onQuery = { [unowned fake] in
            if cancel { batch.cancel() }
            else { fake.allowed = false }
        }
        await batch.value
        #expect(fake.queries == 1)
        #expect(fake.captures.isEmpty)
    }

    @Test(arguments: [false, true])
    func cancellationOrRevocationDiscardsInFlightImagesAndStopsTheBatch(cancel: Bool) async {
        let fake = Fake()
        let targets = (1...5).map { target($0) }
        let batch = Task { await fake.run(targets, windows: targets.map { fake.window($0) }) }
        fake.onCapture = { [unowned fake] _, _ in
            if cancel { batch.cancel() }
            else { fake.allowed = false }
        }
        await batch.value
        #expect(fake.captures.count == 1)
        #expect(fake.received.isEmpty)
    }
}
