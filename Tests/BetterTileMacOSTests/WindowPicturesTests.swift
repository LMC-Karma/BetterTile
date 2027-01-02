@testable import BetterTileMacOS
import BetterTileCore
import BetterTileTestSupport
import CoreVideo
import CoreGraphics
import Dispatch
import ScreenCaptureKit
import Synchronization
import Testing

func pictureBuffer(_ size: WindowPictureBudget.PixelSize) -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
    CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_32BGRA, attributes, &buffer)
    return buffer!
}

/// Fills a rectangle, in pixels from the top left, with one grey.
func fill(_ buffer: CVPixelBuffer, _ area: CGRect? = nil, grey: UInt8) {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let bounds = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
    let area = (area ?? bounds).intersection(bounds)
    guard !area.isEmpty else { return }
    for row in Int(area.minY)..<Int(area.maxY) {
        memset(CVPixelBufferGetBaseAddress(buffer)! + row * CVPixelBufferGetBytesPerRow(buffer) + Int(area.minX) * 4,
               Int32(grey), Int(area.width) * 4)
    }
}

private final class FakePictureSource: WindowPictureSource {
    let calls = Mutex<[WindowPictureBudget.PixelSize]>([])
    let failure: WindowPictureFailure?
    let wrongSize: Bool

    init(failure: WindowPictureFailure? = nil, wrongSize: Bool = false) {
        self.failure = failure
        self.wrongSize = wrongSize
    }

    func capture(_ shot: WindowPictureShot, pixelSize: WindowPictureBudget.PixelSize) async throws(WindowPictureFailure)
        -> (buffer: CVPixelBuffer, frames: [CGWindowID: BTRect]) {
        calls.withLock { $0.append(pixelSize) }
        if let failure { throw failure }
        return (pictureBuffer(wrongSize ? .init(width: 8, height: 8) : pixelSize), shot.subjects.mapValues(\.frame))
    }

    var callCount: Int { calls.withLock(\.count) }
}

private final class Grant: Sendable {
    let value = Mutex(true)
}

private func shot(_ moment: WindowPictureShot.Moment = .before, width: Double, height: Double, scale: Double = 2,
                  overlay: CGWindowID? = nil) -> WindowPictureShot {
    let area = BTRect(x: 0, y: 0, width: width, height: height)
    return WindowPictureShot(moment: moment, display: 1, displayFrame: area, region: area, scale: scale,
                             subjects: [41: .init(process: 655, frame: area)], overlay: overlay)
}

@Suite struct WindowPicturesTests {

    @Test(arguments: [WindowPictureShot.Moment.before, .after, .behind])
    func theGrantIsReadBeforeEveryCapture(_ moment: WindowPictureShot.Moment) async {
        let grant = Grant()
        let source = FakePictureSource()
        let pictures = WindowPictures(isScreenRecordingGranted: { grant.value.withLock { $0 } }, source: source)
        #expect(await pictures.capture(shot(moment, width: 80, height: 60)).picture != nil)
        grant.value.withLock { $0 = false }
        #expect(await pictures.capture(shot(moment, width: 80, height: 60)).failure == .noScreenRecordingAccess)
        #expect(source.callCount == 1)
    }

    @Test func aGrantRevokedDuringTheCaptureDropsThePicture() {
        let source = FakePictureSource()
        let grants = Mutex(0)
        let pictures = WindowPictures(isScreenRecordingGranted: {
            grants.withLock { count in
                count += 1
                return count == 1
            }
        }, source: source)
        for _ in 0..<2 {
            let result = pictures.captureWaiting(shot(width: 16, height: 16), timeout: .seconds(2))
            #expect(result.failure == .noScreenRecordingAccess)
        }
        #expect(source.callCount == 1)
        #expect(grants.withLock { $0 } == 3)
    }

    @Test(arguments: [true, false], [true, false])
    func preparationNeedsBothFreshChecks(granted: Bool, visible: Bool) async {
        let grants = Mutex(0)
        let stacks = Mutex(0)
        var failure: WindowPictureFailure?
        do {
            _ = try await ScreenCaptureKitPictureSource.checkPreparation {
                grants.withLock { $0 += 1 }
                return granted
            } windows: {
                stacks.withLock { $0 += 1 }
                return visible ? 1 : nil
            }
        } catch {
            failure = error
        }
        #expect(grants.withLock { $0 } == 1)
        #expect(stacks.withLock { $0 } == 1)
        #expect(failure == (!granted ? .noScreenRecordingAccess : visible ? nil : .contentMissing))
    }

    /// Tells on which thread a capture reads the window list.
    private struct ListReader: WindowPictureSource {
        final class Box: Sendable { let value = Mutex<Bool?>(nil) }
        let box: Box
        func capture(_ shot: WindowPictureShot, pixelSize: WindowPictureBudget.PixelSize) async throws(WindowPictureFailure)
            -> (buffer: CVPixelBuffer, frames: [CGWindowID: BTRect]) {
            let main = await ScreenCaptureKitPictureSource.readWindowList { pthread_main_np() == 1 }
            box.value.withLock { $0 = main }
            throw .contentMissing
        }
    }

    /// Off the main thread this read and a window update of the main thread
    /// wait for each other until macOS gives up after 500 ms.
    @Test(arguments: [WindowPictureShot.Moment.before, .after, .behind])
    func aStillReadsTheWindowListOnTheMainThread(moment: WindowPictureShot.Moment) async {
        let reader = ListReader(box: .init())
        let pictures = WindowPictures(isScreenRecordingGranted: { true }, source: reader)
        _ = await pictures.capture(shot(moment, width: 80, height: 60))
        #expect(reader.box.value.withLock { $0 } == true)
    }

    /// The main thread cannot do the read while it waits for the picture.
    @MainActor @Test func aCaptureNeverNeedsTheMainThreadThatWaitsForIt() {
        let reader = ListReader(box: .init())
        let pictures = WindowPictures(isScreenRecordingGranted: { true }, source: reader)
        #expect(pictures.captureWaiting(shot(width: 80, height: 60), timeout: .seconds(5)).failure == .contentMissing)
        #expect(reader.box.value.withLock { $0 } == false)
    }

    @Test func aTimedOutCheckKeepsTheOneWaitingSlot() {
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let source = FakePictureSource()
        let pictures = WindowPictures(isScreenRecordingGranted: {
            _ = release.wait(timeout: .now() + 5)
            return false
        }, source: source)
        let shot = shot(width: 16, height: 16)
        #expect(pictures.captureWaiting(shot, timeout: .milliseconds(150)).failure == .timedOut)
        #expect(pictures.captureWaiting(shot, timeout: .milliseconds(150)).failure == .captureBusy)
        #expect(source.callCount == 0)
    }

    @Test(arguments: [false, true])
    func aPreparedScreenshotNeedsPermissionAtDispatch(_ stillGranted: Bool) async {
        let grant = Grant()
        #expect(grant.value.withLock { $0 })
        // The list of shareable windows can arrive after permission changes.
        grant.value.withLock { $0 = stillGranted }
        var requested = false
        _ = await ScreenCaptureKitPictureSource.requestImage(isGranted: { grant.value.withLock { $0 } }) {
            requested = true
            throw WindowPictureFailure.captureFailed
        }
        #expect(requested == stillGranted)
    }

    @Test func motionUsesAnInMemoryStillWithoutShadowsChildrenOrCursor() {
        let config = ScreenCaptureKitPictureSource.configuration(for: .init(width: 941, height: 652))
        #expect(config.width == 941 && config.height == 652)
        #expect(!config.showsCursor && !config.includeChildWindows && config.ignoreShadows)
        #expect(config.dynamicRange == .sdr)
        #expect(config.fileURL == nil)
    }

    @Test(arguments: [(WindowPictureShot.Moment.before, 1.0, WindowPictureBudget.Resolution?.some(.half)),
                      (.after, 1.0, nil), (.after, 64.0, .some(.full)), (.behind, 64.0, .some(.half))])
    func onlyNewContentMustBeSharp(moment: WindowPictureShot.Moment, softMebibytes: Double,
                                   expected: WindowPictureBudget.Resolution?) async {
        let source = FakePictureSource()
        let budget = WindowPictureBudget(softLimit: Int(softMebibytes) * WindowPictureBudget.mebibyte)
        let pictures = WindowPictures(isScreenRecordingGranted: { true }, budget: budget, source: source)
        let result = await pictures.capture(shot(moment, width: 400.5, height: 300))
        #expect(result.picture?.resolution == expected)
        #expect(result.failure == (expected == nil ? .overBudget : nil))
        #expect(source.calls.withLock { $0.first } == expected.map {
            $0 == .full ? .init(width: 801, height: 600) : .init(width: 401, height: 300)
        })
    }

}

@Suite struct WindowPictureStackTests {
    // These synthetic owners must be distinct from this process, even when
    // the test runner gets the same PID that another run used for a fake.
    private let subjectPID = getpid() + 1
    private let otherPID = getpid() + 2
    private let secondPID = getpid() + 3
    private let dockPID = getpid() + 4

    private let frame = CGRect(x: 50, y: 75, width: 320, height: 240)
    private let sensitive = CGRect(x: 621, y: 100, width: 175, height: 205)
    private let beside = CGRect(x: 930, y: 100, width: 70, height: 205)

    private func scene(_ moment: WindowPictureShot.Moment = .before, overlay: CGWindowID? = nil) -> WindowPictureShot {
        WindowPictureShot(moment: moment, display: 1, displayFrame: BTRect(x: 0, y: 0, width: 1000, height: 780),
                          region: BTRect(x: 30, y: 55, width: 900, height: 485), scale: 2,
                          subjects: [41: .init(process: subjectPID, frame: .init(x: 50, y: 75, width: 320, height: 240))],
                          overlay: overlay)
    }

    private func record(_ number: Int, _ owner: pid_t, _ area: CGRect, sharing: Int = 1, level: Int = 0) -> [CFString: Any] {
        [kCGWindowNumber: number, kCGWindowOwnerPID: owner, kCGWindowBounds: area.dictionaryRepresentation,
         kCGWindowLayer: level, kCGWindowAlpha: 1, kCGWindowSharingState: sharing]
    }

    /// The window numbers of these scenes are made up. A panel that another test has open can have the same
    /// number, so a scene names its overlays and never reads the list of open ones.
    private func allows(_ rows: [[CFString: Any]], _ shot: WindowPictureShot? = nil, overlays: Set<CGWindowID> = []) -> Bool {
        ScreenCaptureKitPictureSource.area(for: shot ?? scene(), stack: rows, overlays: overlays, dockSurface: { _, _ in false }) != nil
    }

    /// The area includes windows that cannot obstruct the moving window,
    /// including lower layers.
    @Test(arguments: [WindowPictureShot.Moment.before, .after, .behind])
    func everyVisibleWindowInTheAreaMustAllowSharing(_ moment: WindowPictureShot.Moment) {
        let shot = scene(moment, overlay: 90), moving = record(41, subjectPID, frame)
        #expect(allows([moving, record(42, otherPID, sensitive)], shot))
        #expect(!allows([moving, record(42, otherPID, sensitive, sharing: 0)], shot))
        #expect(!allows([moving, record(42, otherPID, sensitive).filter { $0.key != kCGWindowSharingState }], shot))
        #expect(allows([moving, record(42, otherPID, beside, sharing: 0)], shot))
        for level in [-1, 3] {
            var row = record(43, otherPID, sensitive, sharing: 0, level: level)
            #expect(!allows([moving, row], shot))
            row[kCGWindowSharingState] = 1
            #expect(allows([moving, row], shot))
            row[kCGWindowSharingState] = 0
            row[kCGWindowAlpha] = 0
            #expect(allows([moving, row], shot))
            row[kCGWindowAlpha] = 1
            // Behind every window, our own content counts like any other.
            row[kCGWindowOwnerPID] = getpid()
            #expect(allows([moving, row], shot) == (level > 0))
            row[kCGWindowOwnerPID] = otherPID
            row[kCGWindowBounds] = beside.dictionaryRepresentation
            #expect(allows([moving, row], shot))
        }
        var incomplete = record(44, otherPID, sensitive, sharing: 0)
        incomplete.removeValue(forKey: kCGWindowLayer)
        #expect(!allows([moving, incomplete], shot))
        incomplete.removeValue(forKey: kCGWindowNumber)
        #expect(!allows([moving, incomplete], shot))
        #expect(!allows([record(41, subjectPID, frame, sharing: 0)], shot))
    }

    @Test func onlyOurOwnMotionPanelIsLeftOut() {
        let moving = record(41, subjectPID, frame)
        let panel = record(90, getpid(), frame, sharing: 0)
        for moment in [WindowPictureShot.Moment.before, .after, .behind] {
            #expect(allows([panel, moving], scene(moment, overlay: 90)))
            #expect(!allows([panel, moving], scene(moment)))
            #expect(!allows([panel, moving], scene(moment, overlay: 91)))
            #expect(!allows([record(90, otherPID, frame, sharing: 0), moving], scene(moment, overlay: 90)))
        }
    }

    /// A result pill or halo from the last action must neither stop the next
    /// animation nor appear in its picture.
    @Test(arguments: [0, 1], [0, 25])
    func ourOwnPanelsAreLeftOutOfThePicture(_ sharing: Int, level: Int) {
        let moving = record(41, subjectPID, frame)
        let pill = record(70, getpid(), frame.insetBy(dx: 40, dy: 80), sharing: sharing, level: level)
        let far = record(71, getpid(), beside, sharing: sharing, level: level)
        for moment in [WindowPictureShot.Moment.before, .after, .behind] {
            let area = ScreenCaptureKitPictureSource.area(for: scene(moment, overlay: 90), stack: [pill, far, moving], overlays: [70, 71],
                                                          dockSurface: { _, _ in false })
            #expect(area?.panels == [70])
            #expect(area?.showsOurselves == false)
            #expect(area?.frames.keys.sorted() == [41])
        }
        var hidden = pill
        hidden[kCGWindowAlpha] = 0
        #expect(ScreenCaptureKitPictureSource.area(for: scene(), stack: [hidden, moving], overlays: [70],
                                                   dockSurface: { _, _ in false })?.panels == [70])
        var other = pill
        other[kCGWindowOwnerPID] = otherPID
        #expect(!allows([other, moving], overlays: [70]))
    }

    /// The halo opens at the normal level, like Settings. Only the list of
    /// open overlays tells them apart. A capture reads that list by itself.
    @MainActor @Test(.macOSTestApplication) func anOpenOverlayIsKnownUntilItCloses() throws {
        let panel = OverlayPanel(frame: CGRect(x: 100, y: 100, width: 40, height: 40), defer: false)
        panel.isReleasedWhenClosed = false
        let number = try #require(CGWindowID(exactly: panel.windowNumber))
        // The moving window needs a number that the panel cannot have.
        let moving = number + 1
        var shot = scene()
        shot.subjects = [moving: .init(process: subjectPID, frame: scene().subjects[41]!.frame)]
        let rows = [record(Int(number), getpid(), frame), record(Int(moving), subjectPID, frame)]
        func read() -> ScreenCaptureKitPictureSource.CapturedArea? {
            ScreenCaptureKitPictureSource.area(for: shot, stack: rows, dockSurface: { _, _ in false })
        }
        #expect(OverlayPanel.openNumbers.contains(number))
        #expect(read()?.panels == [number])
        panel.close()
        #expect(!OverlayPanel.openNumbers.contains(number))
        #expect(read() == nil, "An ordinary window of ours covers the moving one")
    }

    /// Settings stays in the picture, so the capture must not leave out
    /// BetterTile as a whole.
    @Test func anOrdinaryWindowOfOursStaysInThePicture() {
        let moving = record(41, subjectPID, frame)
        let read = { (rows: [[CFString: Any]], shot: WindowPictureShot) in
            ScreenCaptureKitPictureSource.area(for: shot, stack: rows, overlays: [], dockSurface: { _, _ in false })
        }
        let settings = record(50, getpid(), frame.insetBy(dx: 20, dy: 20))
        #expect(read([moving, settings], scene())?.showsOurselves == true)
        #expect(read([moving, settings], scene())?.panels == [])
        #expect(read([moving, record(50, getpid(), beside)], scene())?.showsOurselves == false)
        var ours = scene()
        ours.subjects = [41: .init(process: getpid(), frame: ours.subjects[41]!.frame)]
        #expect(read([record(41, getpid(), frame)], ours)?.showsOurselves == true)
    }

    @Test func theFirstPictureNeedsAnUnobscuredWindow() {
        let behind = record(42, otherPID, frame), moving = record(41, subjectPID, frame)
        #expect(allows([moving, behind]))
        #expect(!allows([behind, moving]))
        #expect(!allows([behind]))
        #expect(!allows([moving, moving]))
        #expect(!allows([record(41, otherPID, frame)]))
        #expect(!allows([record(41, subjectPID, frame.offsetBy(dx: 2, dy: 0))]))
        #expect(allows([record(42, otherPID, frame.offsetBy(dx: 320, dy: 0)), moving]))
        // Another of our windows, such as Settings, obscures like any other.
        #expect(!allows([record(50, getpid(), frame), moving]))
        var faded = moving
        faded.removeValue(forKey: kCGWindowAlpha)
        #expect(!allows([faded]))
        for invalid in [0, -1, 2, Double.nan, Double.infinity] {
            faded[kCGWindowAlpha] = invalid
            #expect(!allows([faded]))
        }
        faded[kCGWindowAlpha] = 0.5
        #expect(allows([faded]))
        var unverified = scene()
        unverified.subjects = [:]
        #expect(!allows([moving], unverified))
    }

    /// A floating video over the new place would otherwise travel along with
    /// the window. Another moving window may land there.
    @Test func aLaterPictureNeedsAnUnobscuredWindowToo() {
        let moving = record(41, subjectPID, frame), video = record(60, otherPID, frame.insetBy(dx: 60, dy: 60), level: 3)
        #expect(allows([moving], scene(.after, overlay: 90)))
        #expect(!allows([video, moving], scene(.after, overlay: 90)))
        #expect(allows([video, moving], scene(.behind, overlay: 90)))
        var both = scene(.after, overlay: 90)
        both.subjects[42] = .init(process: secondPID, frame: both.subjects[41]!.frame)
        #expect(allows([record(42, secondPID, frame), moving], both))
        both.moment = .before
        #expect(!allows([record(42, secondPID, frame), moving], both))
    }

    @Test func theHiddenDockSurfaceDoesNotObscure() {
        let screen = CGRect(x: 0, y: 0, width: 1210, height: 834), moving = record(41, subjectPID, frame)
        let dock = Int(CGWindowLevelForKey(.dockWindow))
        func with(_ row: [CFString: Any]) -> Bool {
            ScreenCaptureKitPictureSource.area(for: scene(), stack: [row, moving], overlays: []) { pid, bounds in
                pid == dockPID && bounds == screen
            } != nil
        }
        #expect(with(record(51, dockPID, screen, level: dock)))
        #expect(!with(record(51, otherPID, screen, level: dock)))
        #expect(!with(record(51, dockPID, frame, level: dock)))
        #expect(!with(record(51, dockPID, screen)))
    }
}

private extension Result where Success == WindowPicture, Failure == WindowPictureFailure {
    var picture: WindowPicture? { try? get() }
    var failure: WindowPictureFailure? {
        if case let .failure(failure) = self { return failure }
        return nil
    }
}
