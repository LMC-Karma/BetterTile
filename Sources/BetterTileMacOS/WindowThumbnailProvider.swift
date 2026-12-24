import BetterTileCore
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Takes a still image of each verified window. Windows that do not overlap
/// share one capture, because the window server needs about 25 ms for each
/// capture, whatever it shows. The caller owns the images and
/// cancels the batch when the UI that requested them goes away.
@MainActor
public final class WindowThumbnailProvider {
    public static let batchLimit = 12
    /// The window server draws one capture at a time, about 25 ms each. More
    /// requests only keep it busy while another picture waits for its checks.
    static let workers = 3

    public struct Target: Hashable, Sendable {
        public let number: UInt32
        public let pid: Int32
        public let bundleID: String

        /// Only an exact window on a single verified inactive desktop may be offscreen.
        public let otherDesktop: NativeSpaceID?

        public init(number: UInt32, pid: Int32, bundleID: String, otherDesktop: NativeSpaceID? = nil) {
            self.number = number
            self.pid = pid
            self.bundleID = bundleID
            self.otherDesktop = otherDesktop
        }
    }

    nonisolated public static func preflight() -> Bool {
        SystemScreenCaptureAccess.preflight()
    }

    /// The system check can take a whole display refresh. Keep this blocking
    /// call off the UI executor without retaining a previous grant.
    @concurrent public static func preflightForCapture() async -> Bool {
        !Task.isCancelled && preflight()
    }

    /// Call only from a user action after explaining Screen Recording access.
    public static func requestAccess() -> Bool {
        SystemScreenCaptureAccess().request()
    }

    struct Window {
        let target: Target
        let layer: Int
        let isOnScreen: Bool
        let size: CGSize
        var origin: CGPoint = .zero
        /// The display that shows the whole window. Nil if it needs its own capture.
        var display: Display?
        let capture: @MainActor (SCStreamConfiguration) async throws -> CGImage
        var frame: CGRect { CGRect(origin: origin, size: size) }
    }

    /// One capture of a display shows only the named windows, at their places.
    struct Display {
        let id: UInt32
        let frame: CGRect
        /// Fails if one of the windows is not where the list had it.
        let capture: @MainActor ([Window], CGRect, CGFloat) async throws -> CGImage
    }

    /// A larger shared capture would cost more memory than it saves time.
    static let sharedPixelLimit: CGFloat = 2560 * 1600

    private let hasAccess: @MainActor () async -> Bool
    private let windows: @MainActor (Set<Target>) async throws -> [Window]

    public convenience init() {
        self.init(hasAccess: { await Self.preflightForCapture() }, windows: Self.shareableWindows)
    }

    init(
        hasAccess: @escaping @MainActor () async -> Bool,
        windows: @escaping @MainActor (Set<Target>) async throws -> [Window]
    ) {
        self.hasAccess = hasAccess
        self.windows = windows
    }

    /// The task can be cancelled while the system answers. A result from a
    /// cancelled check cannot start a query, take a picture or publish one.
    private func permitted() async -> Bool {
        guard !Task.isCancelled, await hasAccess() else { return false }
        return !Task.isCancelled
    }

    /// Considers the first 12 entries in order. Failed captures are skipped.
    /// Results arrive in capture completion order and are never cached here.
    public func images(
        for targets: [Target],
        receive: @escaping @MainActor (Target, CGImage) -> Void
    ) async {
        await images(for: targets.filter { $0.otherDesktop == nil }, shouldCapture: { _ in true }, receive: receive)
    }

    /// A row can leave the viewport while enumeration or another capture is
    /// suspended. Recheck eligibility just before starting each screenshot.
    /// Pass `permissionIsFresh` directly after a check of the same grant. It
    /// covers the window list only. Every capture still gets its own checks.
    public func images(
        for targets: [Target],
        shouldCapture: @escaping @MainActor (Target) -> Bool,
        permissionIsFresh: Bool = false,
        titleBarHeight: (@MainActor (Target, CGRect) async -> CGFloat)? = nil,
        receive: @escaping @MainActor (Target, CGImage) -> Void
    ) async {
        var wanted = Set<Target>()
        let requests = targets.prefix(Self.batchLimit).filter {
            $0.number != kCGNullWindowID && $0.pid > 0 && $0.pid != getpid()
                && !$0.bundleID.isEmpty && wanted.insert($0).inserted
        }
        guard !requests.isEmpty, await permissionIsFresh ? !Task.isCancelled : permitted(),
              let available = try? await windows(wanted), !Task.isCancelled else { return }

        var pending = Self.batches(requests.compactMap { target in
            available.first {
                $0.target == target && $0.layer == 0 && $0.isOnScreen == (target.otherDesktop == nil)
            }
        })
        var stopped = false
        var alone: [[Window]] = []
        let reads = Reads()
        let work: @MainActor @Sendable () async -> Void = { [self] in
            while !stopped, !pending.isEmpty {
                let next = pending.removeFirst()
                guard await permitted(), !stopped else {
                    stopped = true
                    return
                }
                let batch = next.filter { shouldCapture($0.target) }
                guard !batch.isEmpty else { continue }
                // The apps answer while the window server draws.
                async let measured = Self.insets(of: batch, reads, titleBarHeight)
                let images = await Self.capture(batch)
                let insets = await measured
                guard !stopped, await permitted(), !stopped else {
                    stopped = true
                    return
                }
                guard let images else {
                    // A window moved during a shared capture. Each one gets
                    // its own now, before the windows that come later.
                    let single = batch.count > 1 ? batch.map { [$0] } : []
                    if pending.isEmpty { alone += single } else { pending = single + pending }
                    continue
                }
                for ((window, image), inset) in zip(zip(batch, images), insets) {
                    receive(window.target, Self.content(of: image, height: window.size.height, inset: inset))
                }
            }
        }

        // Workers claim rows on the main actor. Permission checks and
        // screenshots can overlap. A denial stops every worker.
        func run() async {
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<min(Self.workers, pending.count) { group.addTask { await work() } }
            }
        }
        await run()
        // The other workers had ended. Three take the single captures too.
        guard !stopped, !alone.isEmpty else { return }
        pending = alone
        await run()
    }

    // MARK: Shared captures

    /// Groups windows that one capture can show. The order of the requests
    /// decides, so the first card gets its picture with the first capture.
    static func batches(_ windows: [Window]) -> [[Window]] {
        var result: [[Window]] = []
        for window in windows where scale(for: window.size) != nil {
            let index = window.display == nil ? nil : result.firstIndex { batch in
                guard batch[0].display?.id == window.display?.id,
                      !batch.contains(where: { $0.frame.intersects(window.frame) }) else { return false }
                let (region, scale) = shared(batch + [window])
                // One small window would need all of them at its larger scale.
                guard (batch + [window]).allSatisfy({ (Self.scale(for: $0.size) ?? 0) * 2 >= scale }) else { return false }
                return region.width * region.height * scale * scale <= sharedPixelLimit
            }
            if let index { result[index].append(window) } else { result.append([window]) }
        }
        return result
    }

    private static func shared(_ batch: [Window]) -> (region: CGRect, scale: CGFloat) {
        (batch.dropFirst().reduce(batch[0].frame) { $0.union($1.frame) }.integral,
         batch.compactMap { scale(for: $0.size) }.max() ?? 1)
    }

    /// Nil if the capture failed.
    private static func capture(_ batch: [Window]) async -> [CGImage]? {
        guard batch.count > 1, let display = batch[0].display else {
            guard let window = batch.first, let configuration = configuration(for: window.size),
                  let image = try? await window.capture(configuration) else { return nil }
            return [image]
        }
        let (region, scale) = shared(batch)
        guard let image = try? await display.capture(batch, region, scale), !Task.isCancelled else { return nil }
        return await cut(image, of: region, into: batch.map(\.frame))
    }

    /// Copies each window into its own small picture, so that none of them
    /// keeps the shared one. A pixel that two windows share belongs to
    /// neither. Nil if a window is not in the capture at all.
    @concurrent static func cut(_ image: CGImage, of region: CGRect, into frames: [CGRect]) async -> [CGImage]? {
        let across = CGFloat(image.width) / region.width, down = CGFloat(image.height) / region.height
        var result: [CGImage] = []
        for frame in frames {
            // The slack keeps an edge that is exact apart from rounding errors.
            let left = ((frame.minX - region.minX) * across - 0.01).rounded(.up), right = ((frame.maxX - region.minX) * across + 0.01).rounded(.down)
            let top = ((frame.minY - region.minY) * down - 0.01).rounded(.up), bottom = ((frame.maxY - region.minY) * down + 0.01).rounded(.down)
            guard right > left, bottom > top else { return nil }
            let part = CGRect(x: left, y: top, width: right - left, height: bottom - top)
            guard let size = pixels(for: frame.size), let crop = image.cropping(to: part),
                  let space = image.colorSpace, space.model == .rgb,
                  let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: space, bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                                              | CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(crop, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
            guard !isClear(context), let picture = context.makeImage() else { return nil }
            result.append(picture)
        }
        return result
    }

    nonisolated private static func isClear(_ context: CGContext) -> Bool {
        guard let data = context.data else { return true }
        return !(0..<context.height).contains { row in
            let pixels = data.advanced(by: row * context.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            return (0..<context.width).contains { pixels[$0 * 4 + 3] != 0 }
        }
    }

    /// The part of a display that a shared capture takes, in its own coordinates.
    static func sourceRect(_ region: CGRect, on display: CGRect) -> CGRect {
        region.offsetBy(dx: -display.minX, dy: -display.minY)
    }

    /// False if a window left its place, or closed.
    static func stayed(_ batch: [Window], at frames: [UInt32: CGRect]) -> Bool {
        batch.allSatisfy { frames[$0.target.number] == $0.frame }
    }

    /// The title bar reads of one request. Each one can hold a thread while
    /// an app does not answer, so three run at a time for all its captures.
    @MainActor private final class Reads {
        private var free = workers
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func run(_ read: () async -> CGFloat) async -> CGFloat {
            if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
            defer { if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() } }
            return Task.isCancelled ? 0 : await read()
        }
    }

    private static func insets(of batch: [Window], _ reads: Reads, _ read: (@MainActor (Target, CGRect) async -> CGFloat)?) async -> [CGFloat] {
        guard let read else { return batch.map { _ in 0 } }
        return await withTaskGroup(of: (Int, CGFloat).self) { group in
            for (index, window) in batch.enumerated() {
                group.addTask { (index, await reads.run { await read(window.target, window.frame) }) }
            }
            var result = batch.map { _ in CGFloat(0) }
            for await (index, height) in group { result[index] = height }
            return result
        }
    }

    private static func shareableWindows(_ wanted: Set<Target>) async throws -> [Window] {
        // Only widen enumeration for a batch with a verified other-desktop
        // target. Never turn the additional results into picker rows.
        let localOnly = wanted.allSatisfy { $0.otherDesktop == nil }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: localOnly)
        // A list is not a picture. Each worker checks the grant again before
        // it takes one.
        guard !Task.isCancelled else { return [] }
        let displays = content.displays.map { display in
            Display(id: display.displayID, frame: display.frame) { batch, region, scale in
                let numbers = Set(batch.map(\.target.number))
                let windows = content.windows.filter { numbers.contains($0.windowID) }
                guard windows.count == numbers.count else { throw SharedCaptureFailure() }
                let configuration = Self.still(width: region.width * scale, height: region.height * scale)
                configuration.sourceRect = Self.sourceRect(region, on: display.frame)
                // The cut expects the region to fill the whole capture.
                configuration.preservesAspectRatio = false
                configuration.ignoreShadowsDisplay = true
                configuration.backgroundColor = .clear
                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(display: display, including: windows), configuration: configuration)
                // A window that moved left another part of itself, or of
                // another window, at its old place.
                guard Self.stayed(batch, at: Self.currentFrames(of: numbers)) else { throw SharedCaptureFailure() }
                return image
            }
        }
        return content.windows.compactMap { window in
            guard let target = wanted.first(where: { $0.number == window.windowID }),
                  let owner = window.owningApplication, owner.processID == target.pid,
                  owner.bundleIdentifier == target.bundleID else { return nil }
            return Window(target: target, layer: window.windowLayer, isOnScreen: window.isOnScreen,
                          size: window.frame.size, origin: window.frame.origin,
                          display: target.otherDesktop != nil ? nil : displays.first { $0.frame.contains(window.frame) }) { configuration in
                let filter = SCContentFilter(desktopIndependentWindow: window)
                return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            }
        }
    }

    private struct SharedCaptureFailure: Error {}

    private static func currentFrames(of numbers: Set<UInt32>) -> [UInt32: CGRect] {
        let records = CGWindowListCreateDescriptionFromArray(makeWindowServerIDArray(numbers)) as? [[CFString: Any]] ?? []
        return Dictionary(records.compactMap { record in
            guard let number = record[kCGWindowNumber] as? UInt32, let bounds = record[kCGWindowBounds] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return (number, frame)
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Convert a verified logical inset to the actual downscaled bitmap.
    /// Rounding up removes the seam at the bottom of a native title bar.
    static func content(of image: CGImage, height: CGFloat, inset: CGFloat) -> CGImage {
        guard height.isFinite, inset.isFinite, inset > 0, inset <= height / 4 else { return image }
        let top = (CGFloat(image.height) * (inset / height)).rounded(.up)
        guard top < CGFloat(image.height) else { return image }
        let rect = CGRect(x: 0, y: top, width: CGFloat(image.width), height: CGFloat(image.height) - top)
        return image.cropping(to: rect) ?? image
    }

    nonisolated private static func scale(for size: CGSize) -> CGFloat? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        return min(1, 360 / size.width, 220 / size.height)
    }

    nonisolated private static func pixels(for size: CGSize) -> (width: Int, height: Int)? {
        scale(for: size).map { (max(1, Int((size.width * $0).rounded())), max(1, Int((size.height * $0).rounded()))) }
    }

    private static func configuration(for size: CGSize) -> SCStreamConfiguration? {
        pixels(for: size).map { still(width: CGFloat($0.width), height: CGFloat($0.height)) }
    }

    private static func still(width: CGFloat, height: CGFloat) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(width.rounded()))
        configuration.height = max(1, Int(height.rounded()))
        configuration.preservesAspectRatio = true
        configuration.ignoreShadowsSingleWindow = true
        configuration.includeChildWindows = false
        configuration.showsCursor = false
        configuration.showMouseClicks = false
        configuration.capturesAudio = false
        configuration.captureMicrophone = false
        return configuration
    }
}
