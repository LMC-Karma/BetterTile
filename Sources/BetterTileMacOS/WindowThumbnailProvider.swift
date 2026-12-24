import BetterTileCore
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Takes one still image per verified window. The caller owns the images and
/// cancels the batch when the UI that requested them goes away.
@MainActor
public final class WindowThumbnailProvider {
    public static let batchLimit = 12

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
        let capture: @MainActor (SCStreamConfiguration) async throws -> CGImage
    }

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
    public func images(
        for targets: [Target],
        shouldCapture: @escaping @MainActor (Target) -> Bool,
        titleBarHeight: (@MainActor (Target, CGRect) async -> CGFloat)? = nil,
        receive: @escaping @MainActor (Target, CGImage) -> Void
    ) async {
        var wanted = Set<Target>()
        let requests = targets.prefix(Self.batchLimit).filter {
            $0.number != kCGNullWindowID && $0.pid > 0 && $0.pid != getpid()
                && !$0.bundleID.isEmpty && wanted.insert($0).inserted
        }
        guard !requests.isEmpty, await permitted(),
              let available = try? await windows(wanted), !Task.isCancelled else { return }

        var pending = requests.compactMap { target in
            available.first {
                $0.target == target && $0.layer == 0 && $0.isOnScreen == (target.otherDesktop == nil)
            }
        }.makeIterator()
        var stopped = false
        let work: @MainActor @Sendable () async -> Void = { [self] in
            while !stopped, let window = pending.next() {
                guard let configuration = Self.configuration(for: window.size) else { continue }
                guard await permitted(), !stopped else {
                    stopped = true
                    return
                }
                guard shouldCapture(window.target) else { continue }
                var image = try? await window.capture(configuration)
                if let titleBarHeight, let captured = image, !stopped, !Task.isCancelled {
                    let frame = CGRect(origin: window.origin, size: window.size)
                    let inset = await titleBarHeight(window.target, frame)
                    image = Self.content(of: captured, height: window.size.height, inset: inset)
                }
                guard !stopped, await permitted(), !stopped else {
                    stopped = true
                    return
                }
                if let image { receive(window.target, image) }
            }
        }

        // Workers claim rows on the main actor. Two permission checks or
        // screenshots can overlap. A denial stops both workers.
        async let first: Void = work()
        async let second: Void = work()
        _ = await (first, second)
    }

    private static func shareableWindows(_ wanted: Set<Target>) async throws -> [Window] {
        // Only widen enumeration for a batch with a verified other-desktop
        // target. Never turn the additional results into picker rows.
        let localOnly = wanted.allSatisfy { $0.otherDesktop == nil }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: localOnly)
        guard await preflightForCapture(), !Task.isCancelled else { return [] }
        return content.windows.compactMap { window in
            guard let target = wanted.first(where: { $0.number == window.windowID }),
                  let owner = window.owningApplication, owner.processID == target.pid,
                  owner.bundleIdentifier == target.bundleID else { return nil }
            return Window(target: target, layer: window.windowLayer, isOnScreen: window.isOnScreen,
                          size: window.frame.size, origin: window.frame.origin) { configuration in
                let filter = SCContentFilter(desktopIndependentWindow: window)
                return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            }
        }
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

    private static func configuration(for size: CGSize) -> SCStreamConfiguration? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, 360 / size.width, 220 / size.height)
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((size.width * scale).rounded()))
        configuration.height = max(1, Int((size.height * scale).rounded()))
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
