import Accelerate
import AppKit
import BetterTileCore
import CoreVideo
import ScreenCaptureKit
import Synchronization

/// One still of the motion area. The area belongs to one display.
struct WindowPictureShot: Equatable, Sendable {
    enum Moment: Sendable {
        /// The visible area, just before the windows move.
        case before
        /// The same area with the windows at their new frames. BetterTile's
        /// own motion panel covers them and is left out.
        case after
        /// What the moving windows leave behind: the area without them.
        case behind
    }

    /// The coordinator supplies the owner and geometry it just verified.
    struct Subject: Equatable, Sendable {
        var process: Int32
        var frame: BTRect
    }

    var moment = Moment.before
    var display: CGDirectDisplayID
    var displayFrame: BTRect
    var region: BTRect
    /// The display's backing scale.
    var scale: Double
    /// The moving windows.
    var subjects: [CGWindowID: Subject]
    /// The motion panel that is on screen now. No picture may contain it.
    var overlay: CGWindowID?

    func matches(_ bounds: CGRect) -> Bool {
        displayFrame == BTRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height)
            && region.size.width > 0 && region.size.height > 0
            && region.minX >= displayFrame.minX && region.maxX <= displayFrame.maxX
            && region.minY >= displayFrame.minY && region.maxY <= displayFrame.maxY
    }

    /// An application can round its new size, for example a terminal to
    /// whole cells. The picture then shows the frame it chose.
    func matches(_ number: CGWindowID, owner: Int32?, frame: BTRect) -> Bool {
        guard let subject = subjects[number], subject.process > 0, subject.process == owner else { return false }
        switch moment {
        case .before: return subject.frame.approximatelyEquals(frame, tolerance: 1)
        case .behind: return true
        case .after:
            return abs(subject.frame.minX - frame.minX) <= 3 && abs(subject.frame.minY - frame.minY) <= 3
                && abs(subject.frame.size.width - frame.size.width) <= 32
                && abs(subject.frame.size.height - frame.size.height) <= 32
        }
    }

    var pixelSize: WindowPictureBudget.PixelSize {
        .init(width: region.size.width, height: region.size.height, scale: scale)
    }
}

/// A picture held in an IOSurface-backed pixel buffer. A layer shows it
/// without a copy. Dropping the last reference frees it.
final class WindowPicture: @unchecked Sendable {
    /// One moving window in the picture.
    struct Crop: Equatable, Sendable {
        var frame: BTRect
        /// The one row and column that grow when the window is drawn larger
        /// than its picture, as a unit rectangle of the crop.
        var center: CGRect
    }

    /// Immutable after capture. Only layers and comparisons read it.
    let pixelBuffer: CVPixelBuffer
    let resolution: WindowPictureBudget.Resolution
    let shot: WindowPictureShot
    let crops: [CGWindowID: Crop]

    /// - Parameter frames: The windows' real frames when the picture was taken.
    init(pixelBuffer: CVPixelBuffer, resolution: WindowPictureBudget.Resolution, shot: WindowPictureShot,
         frames: [CGWindowID: BTRect]) {
        self.pixelBuffer = pixelBuffer
        self.resolution = resolution
        self.shot = shot
        let pixels = WindowPicturePixels(pixelBuffer)
        crops = frames.mapValues { frame in
            let area = Self.area(of: frame, in: shot.region, scale: shot.scale * resolution.scale)
            return Crop(frame: frame, center: pixels?.growingLines(in: area, scale: shot.scale * resolution.scale)
                ?? CGRect(x: 0, y: 0, width: 1, height: 1))
        }
    }

    /// Device pixels for each point.
    var scale: Double { shot.scale * resolution.scale }
    /// The surface to use as a layer's contents.
    var surface: IOSurface? { CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() }
    var pixelSize: WindowPictureBudget.PixelSize {
        .init(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
    }
    var bytes: Int { CVPixelBufferGetDataSize(pixelBuffer) }

    /// True when the window shows the same pixels in both pictures, as far as
    /// both frames reach from the top-left corner. After a resize this means
    /// that the application has not drawn its new layout yet.
    func shows(_ number: CGWindowID, like other: WindowPicture) -> Bool {
        guard scale == other.scale, let crop = crops[number], let old = other.crops[number],
              let mine = WindowPicturePixels(pixelBuffer), let theirs = WindowPicturePixels(other.pixelBuffer) else { return false }
        return mine.equals(theirs, at: Self.area(of: crop.frame, in: shot.region, scale: scale),
                           and: Self.area(of: old.frame, in: other.shot.region, scale: scale), corner: Int(28 * scale))
    }

    private static func area(of frame: BTRect, in region: BTRect, scale: Double) -> CGRect {
        let left = ((frame.minX - region.minX) * scale).rounded(), top = ((frame.minY - region.minY) * scale).rounded()
        return CGRect(x: left, y: top, width: ((frame.maxX - region.minX) * scale).rounded() - left,
                      height: ((frame.maxY - region.minY) * scale).rounded() - top)
    }
}

/// Reads a BGRA buffer. The buffer stays locked while this value lives.
private final class WindowPicturePixels {
    private let buffer: CVPixelBuffer
    private let base: UnsafeRawPointer
    private let stride: Int
    private let bounds: CGRect

    init?(_ buffer: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
            return nil
        }
        self.buffer = buffer
        self.base = UnsafeRawPointer(base)
        stride = CVPixelBufferGetBytesPerRow(buffer)
        bounds = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
    }

    deinit { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

    /// Ignores the four corners: the desktop shows past their curve.
    func equals(_ other: WindowPicturePixels, at area: CGRect, and otherArea: CGRect, corner: Int) -> Bool {
        let area = area.intersection(bounds), otherArea = otherArea.intersection(other.bounds)
        let width = Int(min(area.width, otherArea.width)), height = Int(min(area.height, otherArea.height))
        guard width > corner * 2, height > corner * 2 else { return false }
        return (0..<height).allSatisfy { row in
            let inset = row < corner || row >= height - corner ? corner : 0
            return memcmp(base + (Int(area.minY) + row) * stride + (Int(area.minX) + inset) * 4,
                          other.base + (Int(otherArea.minY) + row) * other.stride + (Int(otherArea.minX) + inset) * 4,
                          (width - inset * 2) * 4) == 0
        }
    }

    /// Picks the column and the row near the right and bottom edges that can
    /// repeat with the least visible effect: the middle of the widest band of
    /// lines that look the same. Everything outside them keeps its size.
    ///
    /// The column stays in the narrow right margin, so a group of toolbar
    /// controls is not split. The row can lie above a bar at the bottom,
    /// which then follows the edge.
    func growingLines(in area: CGRect, scale: Double) -> CGRect? {
        guard bounds.contains(area), area.width >= 16, area.height >= 16 else { return nil }
        let origin = Int(area.minY) * stride + Int(area.minX) * 4, width = Int(area.width), height = Int(area.height)
        let x = quietLine(count: width, reach: Int(24 * scale)) { column in
            self.samples(at: origin + column * 4, step: self.stride * 4, count: height / 4)
        }
        let y = quietLine(count: height, reach: Int(80 * scale)) { row in
            self.samples(at: origin + row * self.stride, step: 16, count: width / 4)
        }
        return CGRect(x: Double(x) / area.width, y: Double(y) / area.height, width: 1 / area.width, height: 1 / area.height)
    }

    /// The green channel of every fourth pixel on a line. Small text still
    /// counts, and this runs while a placement waits.
    private func samples(at offset: Int, step: Int, count: Int) -> [Float] {
        var line = [Float](repeating: 0, count: count)
        vDSP_vfltu8((base + offset + 1).assumingMemoryBound(to: UInt8.self), step, &line, 1, vDSP_Length(count))
        return line
    }

    private func quietLine(count: Int, reach: Int, line: (Int) -> [Float]) -> Int {
        let edge = 4, last = count - 1 - edge
        let first = max(edge, last - min(reach, count / 3))
        var previous = line(last)
        // The mean change between each line and the next.
        let changes = Swift.stride(from: last - 1, through: first, by: -1).map { index in
            let current = line(index)
            defer { previous = current }
            return vDSP.meanMagnitude(vDSP.subtract(previous, current))
        }
        guard let calm = changes.min() else { return last }
        var best = (start: 0, length: 0), start = 0
        for index in 0...changes.count {
            if index < changes.count, changes[index] <= calm + 0.05 { continue }
            if index - start > best.length { best = (start, index - start) }
            start = index + 1
        }
        return last - best.start - best.length / 2
    }
}

enum WindowPictureFailure: Error, Equatable, Sendable {
    /// Screen Recording is not granted. Nothing asked the user.
    case noScreenRecordingAccess
    /// Even at half resolution the picture passes the hard limit.
    case overBudget
    /// A window or display is not on screen.
    case contentMissing
    /// ScreenCaptureKit returned no picture.
    case captureFailed
    /// A previous request still owns the one synchronous capture slot.
    case captureBusy
    /// A waiting capture took longer than its limit.
    case timedOut
}

/// Takes the pictures. Tests replace ScreenCaptureKit with a fake.
protocol WindowPictureSource: Sendable {
    /// A pixel buffer of the given size, and the real frames of the shot's windows.
    func capture(_ shot: WindowPictureShot, pixelSize: WindowPictureBudget.PixelSize) async throws(WindowPictureFailure)
        -> (buffer: CVPixelBuffer, frames: [CGWindowID: BTRect])
}

/// Captures only the area of one motion, just before and during it.
///
/// It checks Screen Recording around every capture and never prompts. A
/// picture must pass the memory budget first.
struct WindowPictures: Sendable {
    private let customGrant: (@Sendable () -> Bool)?
    // One outstanding synchronous capture, even if its caller timed out.
    private final class PendingCapture: Sendable { let busy = Mutex(false) }
    private let pending = PendingCapture()
    private let budget: WindowPictureBudget
    private let source: any WindowPictureSource

    /// - Parameter isScreenRecordingGranted: Read before every capture, so a
    ///   revoked grant takes effect at once. It must not prompt. Nil reads
    ///   the system grant.
    init(isScreenRecordingGranted: (@Sendable () -> Bool)? = nil, budget: WindowPictureBudget = WindowPictureBudget(),
         source: any WindowPictureSource = ScreenCaptureKitPictureSource()) {
        customGrant = isScreenRecordingGranted
        self.budget = budget
        self.source = source
    }

    /// True when a capture can start now. It does not prompt.
    var isAvailable: Bool {
        if let customGrant {
            guard customGrant() else { return false }
            if !(source is ScreenCaptureKitPictureSource) { return true }
        }
        return SystemScreenCaptureAccess.preflight()
    }

    /// Looks up the displays ahead of a motion, so its first picture needs no
    /// lookup. It reads no pixels. A custom source never reads the system.
    @concurrent
    func prepare() async {
        guard let live = source as? ScreenCaptureKitPictureSource, customGrant == nil,
              !pending.busy.withLock({ $0 }), isAvailable else { return }
        await live.prepare()
    }

    /// True inside a capture that the main thread waits for.
    @TaskLocal static var mainThreadWaits = false

    /// Captures and waits on the calling thread, at most `timeout`.
    ///
    /// The capture runs on other threads and never needs the caller's, so the
    /// main thread may wait here without running its run loop. A late result
    /// is dropped and freed.
    func captureWaiting(_ shot: WindowPictureShot, timeout: Duration) -> Result<WindowPicture, WindowPictureFailure> {
        guard timeout > .zero else { return .failure(.timedOut) }
        guard pending.busy.withLock({ busy in
            guard !busy else { return false }
            busy = true
            return true
        }) else { return .failure(.captureBusy) }
        let done = DispatchSemaphore(value: 0)
        let box = WaitingResult()
        let task = Task.detached(priority: .userInitiated) { [self] in
            let captured = await Self.$mainThreadWaits.withValue(true) { await capture(shot) }
            if !Task.isCancelled { box.value.withLock { $0 = captured } }
            pending.busy.withLock { $0 = false }
            done.signal()
        }
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) * 1e-18
        guard done.wait(timeout: .now() + seconds) == .success else {
            task.cancel()
            return .failure(.timedOut)
        }
        return box.value.withLock { $0 } ?? .failure(.captureFailed)
    }

    /// The picture, or the reason there is none.
    @concurrent
    func capture(_ shot: WindowPictureShot) async -> Result<WindowPicture, WindowPictureFailure> {
        guard !Task.isCancelled else { return .failure(.timedOut) }
        // A custom policy can veto a request. The live source always checks
        // the system grant itself, just before it asks for pixels.
        if let customGrant {
            guard customGrant() else { return .failure(.noScreenRecordingAccess) }
        } else if !(source is ScreenCaptureKitPictureSource) {
            guard SystemScreenCaptureAccess.preflight() else { return .failure(.noScreenRecordingAccess) }
        }
        // The first picture may be soft. New content must match the real
        // window that follows it. The background only shows between moving
        // windows for a moment.
        guard let allowed = budget.resolution(for: shot.pixelSize),
              shot.moment != .after || allowed == .full else { return .failure(.overBudget) }
        let resolution = shot.moment == .behind ? .half : allowed
        let size = WindowPictureBudget.pixelSize(shot.pixelSize, at: resolution)
        do {
            let (buffer, frames) = try await source.capture(shot, pixelSize: size)
            guard !Task.isCancelled else { return .failure(.timedOut) }
            guard isAvailable else { return .failure(.noScreenRecordingAccess) }
            guard CVPixelBufferGetWidth(buffer) == size.width, CVPixelBufferGetHeight(buffer) == size.height,
                  CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferGetIOSurface(buffer) != nil,
                  Set(frames.keys) == Set(shot.subjects.keys) else { return .failure(.captureFailed) }
            return .success(WindowPicture(pixelBuffer: buffer, resolution: resolution, shot: shot, frames: frames))
        } catch {
            return .failure(error)
        }
    }
}

/// Takes pictures with `SCScreenshotManager`. Each result is a BGRA,
/// IOSurface-backed pixel buffer.
final class ScreenCaptureKitPictureSource: WindowPictureSource {
    /// ScreenCaptureKit's description of a display: its number and size. It
    /// is immutable and holds no pixels and no window.
    private struct Display: @unchecked Sendable { let value: SCDisplay }
    /// ScreenCaptureKit's description of BetterTile. A filter without this
    /// application also leaves out panels that open later.
    private struct Known: @unchecked Sendable {
        var displays: [CGDirectDisplayID: Display] = [:]
        var ourselves: SCRunningApplication?
    }
    private let known = Mutex(Known())

    init() {}

    /// Keeps only the displays and BetterTile itself of the answer. It names
    /// no window and no other application.
    func prepare() async {
        guard known.withLock({ $0.displays.isEmpty || $0.ourselves == nil }) else { return }
        _ = try? await shareable()
    }

    private func shareable() async throws(WindowPictureFailure) -> SCShareableContent {
        guard !Task.isCancelled else { throw .timedOut }
        // A list of on-screen windows does not name BetterTile while all its
        // windows are closed.
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { throw .captureFailed }
        let found = Known(displays: Dictionary(content.displays.map { ($0.displayID, Display(value: $0)) }, uniquingKeysWith: { _, last in last }),
                          ourselves: content.applications.first { $0.processID == getpid() })
        known.withLock { $0 = found }
        return content
    }

    /// Both checks can block on a cold start. Keep the child in the capture
    /// scope so a timeout cannot release the slot while a check is running.
    static func checkPreparation<Checked: Sendable>(
        grant: @Sendable () -> Bool, windows: @Sendable () async -> Checked?
    ) async throws(WindowPictureFailure) -> Checked {
        guard !Task.isCancelled else { throw .timedOut }
        async let granted = grant()
        let checked = await windows()
        guard await granted else { throw .noScreenRecordingAccess }
        guard !Task.isCancelled else { throw .timedOut }
        guard let checked else { throw .contentMissing }
        return checked
    }

    func capture(_ shot: WindowPictureShot, pixelSize: WindowPictureBudget.PixelSize) async throws(WindowPictureFailure)
        -> (buffer: CVPixelBuffer, frames: [CGWindowID: BTRect]) {
        // Reject an obstructed window before waiting for ScreenCaptureKit,
        // and check again on both sides of the picture.
        let before = try await Self.checkPreparation(grant: SystemScreenCaptureAccess.preflight) { await Self.area(for: shot) }
        let (filter, leavesOutOurselves) = try await filter(for: shot, area: before)
        let configuration = Self.configuration(for: pixelSize)
        configuration.sourceRect = CGRect(x: shot.region.minX - shot.displayFrame.minX, y: shot.region.minY - shot.displayFrame.minY,
                                          width: shot.region.size.width, height: shot.region.size.height)
        let image = await Self.requestImage {
            try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: configuration).sdrImage
        }
        guard !Task.isCancelled else { throw .timedOut }
        guard let image, image.width == pixelSize.width, image.height == pixelSize.height,
              let buffer = Self.surface(for: image) else {
            known.withLock { $0 = Known() }
            throw .captureFailed
        }
        // A window that moved or got covered meanwhile spoils the picture.
        // Nothing in the picture depends on the frames of excluded windows. A
        // window of ours that appeared meanwhile must be treated right too.
        // After the time limit the main thread no longer waits.
        guard !Task.isCancelled else { throw .timedOut }
        guard let after = await Self.area(for: shot),
              leavesOutOurselves ? !after.showsOurselves : after.panels.isSubset(of: before.panels),
              after.frames == before.frames || shot.moment == .behind else { throw .contentMissing }
        return (buffer, before.frames)
    }

    /// The coordinator verified each window, and the window list confirmed it
    /// a moment ago. So most filters need only the display and BetterTile
    /// itself, and no new list of windows.
    private func filter(for shot: WindowPictureShot, area: CapturedArea) async throws(WindowPictureFailure)
        -> sending (filter: SCContentFilter, leavesOutOurselves: Bool) {
        guard shot.moment == .before || shot.overlay != nil else { throw .contentMissing }
        let known = known.withLock { $0 }
        if shot.moment != .behind, let display = known.displays[shot.display]?.value, shot.matches(display.frame) {
            if let ourselves = known.ourselves, !area.showsOurselves {
                return (SCContentFilter(display: display, excludingApplications: [ourselves], exceptingWindows: []), true)
            }
            if shot.overlay == nil, area.panels.isEmpty { return (SCContentFilter(display: display, excludingWindows: []), false) }
        }
        let content = try await shareable()
        guard let display = content.displays.first(where: { $0.displayID == shot.display }), shot.matches(display.frame)
        else { throw .contentMissing }
        // macOS can ignore the panel's nonsharing request, so name it.
        var excluded: Set<CGWindowID> = []
        if let overlay = shot.overlay { excluded.insert(overlay) }
        if shot.moment == .behind { excluded.formUnion(shot.subjects.keys) }
        // A panel of ours may have closed since the check, so none must exist.
        let windows = content.windows.filter { excluded.contains($0.windowID) || area.panels.contains($0.windowID) }
        guard Set(windows.map(\.windowID)).isSuperset(of: excluded) else { throw .contentMissing }
        return (SCContentFilter(display: display, excludingWindows: windows), false)
    }

    /// A single still. A sample stream would show the recording indicator.
    /// Keep only the requested crop in memory. A wide snap can span the display.
    static func configuration(for pixels: WindowPictureBudget.PixelSize) -> SCScreenshotConfiguration {
        let configuration = SCScreenshotConfiguration()
        configuration.width = pixels.width
        configuration.height = pixels.height
        configuration.dynamicRange = .sdr
        configuration.showsCursor = false
        configuration.includeChildWindows = false
        configuration.ignoreShadows = true
        return configuration
    }

    /// Keep the image's colour space so Core Graphics can copy directly into
    /// the BGRA surface shared by the moving and stationary layers.
    static func surface(for image: CGImage) -> CVPixelBuffer? {
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        var buffer: CVPixelBuffer?
        guard let space = image.colorSpace, space.model == .rgb,
              CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA,
                                  attributes, &buffer) == kCVReturnSuccess,
              let buffer, CVPixelBufferGetIOSurface(buffer) != nil,
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let address = CVPixelBufferGetBaseAddress(buffer),
              let context = CGContext(data: address, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: space, bitmapInfo: format) else { return nil }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }

    static func requestImage(
        isGranted: () -> Bool = SystemScreenCaptureAccess.preflight,
        capture: () async throws -> CGImage?
    ) async -> CGImage? {
        // The display lookup can suspend after the first preflight. Check
        // the grant again just before asking for any pixels.
        guard !Task.isCancelled, isGranted(), !Task.isCancelled else { return nil }
        return try? await capture()
    }

    /// Reads stacking and sharing flags without requesting any pixels.
    private static func area(for shot: WindowPictureShot) async -> CapturedArea? {
        await readWindowList {
            guard shot.matches(CGDisplayBounds(shot.display)),
                  let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                    as? [[CFString: Any]] else { return nil }
            return area(for: shot, stack: rows)
        }
    }

    /// From another thread, a read of the window list holds a window-server
    /// lock while it waits for a window update of the main thread, and that
    /// update needs the same lock. macOS ends this only after 500 ms, and
    /// BetterTile stands still until then. So the main thread reads the list.
    /// While it waits for a capture it cannot read, but it cannot update a
    /// window either.
    static func readWindowList<Value: Sendable>(_ read: @Sendable () -> Value) async -> Value {
        WindowPictures.mainThreadWaits ? read() : await MainActor.run(body: read)
    }

    /// The real frame of each moving window, and our own overlays that the
    /// picture must leave out, such as a result pill or the focus halo.
    struct CapturedArea: Equatable, Sendable {
        var frames: [CGWindowID: BTRect] = [:]
        var panels: Set<CGWindowID> = []
        /// An ordinary window of ours, such as Settings, belongs in the
        /// picture like the window of any other application.
        var showsOurselves = false
    }

    /// While anything records or shares the screen, macOS also lists the
    /// pointer as a window. A still never includes the pointer.
    private static func isPointer(_ info: [CFString: Any], level: Int) -> Bool {
        level == CGWindowLevelForKey(.cursorWindow) && info[kCGWindowOwnerName] as? String == "Window Server"
    }

    /// The Dock owns a screen-sized surface even while hidden. Its nonzero
    /// window level stays above both the real window and its normal-level
    /// picture. Keep treating other overlays and Dock tiles as obstructions.
    private static func isDockSurface(_ owner: pid_t, _ rect: CGRect) -> Bool {
        var display = CGDirectDisplayID()
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(CGPoint(x: rect.midX, y: rect.midY), 1, &display, &count) == .success,
              count == 1, CGDisplayBounds(display) == rect,
              let app = RunningApplicationLookup.application(processIdentifier: owner), !app.isTerminated,
              app.bundleIdentifier == DockSession.bundleIdentifier else { return false }
        return app.bundleURL?.path == "/System/Library/CoreServices/Dock.app"
    }

    /// An obscured window would show another window's pixels, for example a
    /// floating video, and carry them along. So nothing may cover it. Every visible window in the area must
    /// allow sharing, at every moment. Our own overlays need not: the capture
    /// filter leaves them out. A halo is an overlay at the normal level.
    /// - Returns: nil when the area may not be captured.
    static func area(
        for shot: WindowPictureShot, stack: [[CFString: Any]], overlays: Set<CGWindowID> = OverlayPanel.openNumbers,
        dockSurface: (pid_t, CGRect) -> Bool = isDockSurface
    ) -> CapturedArea? {
        guard !shot.subjects.isEmpty, shot.subjects[0] == nil else { return nil }
        var area = CapturedArea()
        var above: [BTRect] = []
        for info in stack {
            let number = (info[kCGWindowNumber] as? NSNumber)?.uint32Value
            let owner = (info[kCGWindowOwnerPID] as? NSNumber)?.int32Value
            // The filter leaves out our own motion panel by its number.
            if let overlay = shot.overlay, number == overlay, owner == getpid() { continue }
            let alpha = (info[kCGWindowAlpha] as? NSNumber)?.doubleValue
            guard let bounds = info[kCGWindowBounds] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else {
                if alpha != 0 { return nil }
                continue
            }
            guard !rect.isEmpty else { continue }
            let frame = BTRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
            let level = (info[kCGWindowLayer] as? NSNumber)?.intValue
            if let number, let level, shot.subjects[number] == nil {
                if owner == getpid(), level > 0 || overlays.contains(number) {
                    // A pill at zero opacity can appear during the capture.
                    if shot.region.intersection(frame) != nil { area.panels.insert(number) }
                    continue
                }
                if isPointer(info, level: level) { continue }
            }
            if owner == getpid(), alpha != 0, shot.region.intersection(frame) != nil { area.showsOurselves = true }
            let sharing = (info[kCGWindowSharingState] as? NSNumber)?.uint32Value
            // The picture includes the entire visible area. A window need not
            // obstruct a source to contribute pixels, even below normal level.
            if alpha != 0, shot.region.intersection(frame) != nil {
                guard sharing == CGWindowSharingType.readOnly.rawValue ||
                        sharing == CGWindowSharingType.readWrite.rawValue else { return nil }
            }
            guard let number, let level, level >= 0 else { continue }
            if shot.subjects[number] != nil {
                guard area.frames.updateValue(frame, forKey: number) == nil, level == 0,
                      let alpha, alpha > 0, alpha <= 1, let sharing, sharing != CGWindowSharingType.none.rawValue,
                      shot.matches(number, owner: owner, frame: frame) else {
                    MotionTrace.worker("PictureSourceRejected")
                    return nil
                }
                guard shot.moment == .behind || !above.contains(where: { $0.intersection(frame) != nil }) else {
                    MotionTrace.worker("PictureSourceObscured")
                    return nil
                }
            }
            // Our own Settings window obscures content like any other app.
            if alpha != 0 {
                if level == CGWindowLevelForKey(.dockWindow), let owner, dockSurface(owner, rect) { continue }
                // A moving window lands above or below another one at its
                // real place, so the later stills show it there.
                if shot.moment != .before, shot.subjects[number] != nil { continue }
                above.append(frame)
            }
        }
        return area.frames.count == shot.subjects.count ? area : nil
    }
}

private final class WaitingResult: Sendable {
    let value = Mutex<Result<WindowPicture, WindowPictureFailure>?>(nil)
}
