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

    /// The check directly before a list covers that list, and no picture.
    @Test func aFreshPermissionCoversTheListOnly() async {
        for fresh in [true, false] {
            let fake = Fake(), wanted = target(1)
            var checks = 0
            let provider = WindowThumbnailProvider(hasAccess: { checks += 1; return false }) { _ in
                fake.queries += 1
                return [fake.window(wanted)]
            }
            await provider.images(for: [wanted], shouldCapture: { _ in true }, permissionIsFresh: fresh) { target, _ in
                fake.received.append(target)
            }
            #expect(fake.queries == (fresh ? 1 : 0) && checks == 1)
            #expect(fake.captures.isEmpty && fake.received.isEmpty)
        }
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

    @Test func oneQueryFeedsAtMostTwelveCapturesAndThreeWorkers() async {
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
        #expect(peak == 3)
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

    // MARK: Shared captures

    /// A window at a place on a display.
    private func placed(_ number: UInt32, _ frame: CGRect, on display: WindowThumbnailProvider.Display?, _ fake: Fake) -> Window {
        var window = fake.window(target(number), size: frame.size)
        window.origin = frame.origin
        window.display = display
        return window
    }

    private static func bitmap(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void = { _ in }) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(context)
        return context.makeImage()!
    }

    @Test func windowsThatDoNotOverlapShareOneCapture() async {
        let fake = Fake()
        var shared: [[UInt32]] = []
        var fails = false
        let screen = CGRect(x: 1000, y: 0, width: 1600, height: 900)
        let display = WindowThumbnailProvider.Display(id: 1, frame: screen) { batch, region, scale in
            shared.append(batch.map(\.target.number))
            if fails { throw CocoaError(.fileNoSuchFile) }
            return Self.bitmap(Int((region.width * scale).rounded()), Int((region.height * scale).rounded())) {
                $0.fill(CGRect(x: 0, y: 0, width: 4000, height: 4000))
            }
        }
        let windows = [
            placed(1, CGRect(x: 1000, y: 0, width: 800, height: 900), on: display, fake),
            // Its edge touches the first window.
            placed(2, CGRect(x: 1800, y: 0, width: 800, height: 450), on: display, fake),
            placed(3, CGRect(x: 1400, y: 300, width: 800, height: 450), on: display, fake),
            // On another desktop, or partly off the display.
            placed(4, CGRect(x: 1800, y: 450, width: 800, height: 450), on: nil, fake),
            placed(5, CGRect(x: 1800, y: 450, width: 800, height: 450), on: display, fake),
        ]
        await fake.run(windows.map(\.target), windows: windows)
        #expect(shared == [[1, 2, 5]] && fake.captures.map(\.number) == [3, 4])
        #expect(Set(fake.received.map(\.number)) == [1, 2, 3, 4, 5] && fake.received.count == 5)

        // A window moved during the capture: each one gets its own.
        fails = true
        shared = []
        fake.captures = []
        fake.received = []
        await fake.run(windows.map(\.target), windows: windows)
        #expect(shared.count == 1 && Set(fake.captures.map(\.number)) == [1, 2, 3, 4, 5])
        #expect(fake.received.count == 5)
    }

    @Test func aSharedCaptureStillNeedsThePermissionAndEveryRow() async {
        let fake = Fake()
        var visible: Set<UInt32> = [1, 2]
        var shared: [[UInt32]] = []
        let display = WindowThumbnailProvider.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 900, height: 300)) { batch, region, scale in
            shared.append(batch.map(\.target.number))
            fake.allowed = shared.count == 1
            return Self.bitmap(Int((region.width * scale).rounded()), Int((region.height * scale).rounded())) {
                $0.fill(CGRect(x: 0, y: 0, width: 4000, height: 4000))
            }
        }
        let windows = (0..<3).map { placed(UInt32($0 + 1), CGRect(x: Double($0) * 300, y: 0, width: 300, height: 300), on: display, fake) }
        func run() async {
            await WindowThumbnailProvider(hasAccess: { fake.allowed }, windows: { _ in windows })
                .images(for: windows.map(\.target), shouldCapture: { visible.contains($0.number) }) { target, _ in fake.received.append(target) }
        }
        await run()
        #expect(shared == [[1, 2]] && fake.received.map(\.number) == [1, 2])
        // The grant goes away while the window server draws.
        visible = [1, 2, 3]
        await run()
        #expect(shared.count == 2 && fake.received.count == 2 && fake.captures.isEmpty)
    }

    @Test func aMovedOrClosedWindowSpoilsASharedCapture() {
        let fake = Fake()
        let frames = [CGRect(x: -900, y: 40, width: 400, height: 300), CGRect(x: -500, y: 40, width: 400, height: 300)]
        let batch = frames.enumerated().map { placed(UInt32($0 + 1), $1, on: nil, fake) }
        #expect(WindowThumbnailProvider.stayed(batch, at: [1: frames[0], 2: frames[1]]))
        #expect(!WindowThumbnailProvider.stayed(batch, at: [1: frames[0], 2: frames[1].offsetBy(dx: 1, dy: 0)]))
        #expect(!WindowThumbnailProvider.stayed(batch, at: [1: frames[0]]))
        // A display to the left of the main one.
        #expect(WindowThumbnailProvider.sourceRect(frames[0].union(frames[1]), on: CGRect(x: -1000, y: 20, width: 1000, height: 700))
            == CGRect(x: 100, y: 20, width: 800, height: 300))
    }

    /// The window is not where the capture looked, for example while macOS shows the desktop.
    @Test func anEmptyCutIsNoPicture() async {
        let image = Self.bitmap(200, 100) { $0.fill(CGRect(x: 0, y: 0, width: 100, height: 100)) }
        let left = CGRect(x: 0, y: 0, width: 100, height: 100), region = CGRect(x: 0, y: 0, width: 200, height: 100)
        #expect(await WindowThumbnailProvider.cut(image, of: region, into: [left])?.count == 1)
        #expect(await WindowThumbnailProvider.cut(image, of: region, into: [left, left.offsetBy(dx: 100, dy: 0)]) == nil)
    }

    @Test func eachWindowIsCutOutWithoutItsNeighbour() async throws {
        // Red and blue halves with a clear strip below, at half size.
        let image = Self.bitmap(720, 220) {
            $0.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            $0.fill(CGRect(x: 0, y: 20, width: 360, height: 200))
            $0.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            $0.fill(CGRect(x: 360, y: 20, width: 360, height: 200))
        }
        let region = CGRect(x: 100, y: 50, width: 1440, height: 440)
        let parts = try #require(await WindowThumbnailProvider.cut(image, of: region, into: [
            CGRect(x: 100, y: 50, width: 720, height: 400), CGRect(x: 820, y: 50, width: 720, height: 400),
        ]))
        for (part, blue) in zip(parts, [false, true]) {
            #expect(part.width == 360 && part.height == 200)
            let data = try #require(part.dataProvider?.data as Data?)
            for (x, y) in [(0, 0), (359, 0), (0, 199), (359, 199), (180, 100)] {
                let at = y * part.bytesPerRow + x * 4
                // Stored as blue, green, red, alpha.
                #expect(Array(data[at..<(at + 4)]) == (blue ? [255, 0, 0, 255] : [0, 0, 255, 255]))
            }
        }
    }
}
