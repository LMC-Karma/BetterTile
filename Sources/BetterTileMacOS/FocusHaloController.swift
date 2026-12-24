import AppKit
import BetterTileCore
import os
import QuartzCore

/// The window that receives a Focus halo.
public struct FocusHaloTarget: Equatable, Sendable {
    public var windowID: WindowID
    /// The window's frame in top-left logical points.
    public var frame: BTRect
    /// The window's WindowServer number. The halo is ordered just above it.
    public var windowNumber: Int
    /// The shared corner radius in points.
    public var cornerRadius: Double

    public init(windowID: WindowID, frame: BTRect, windowNumber: Int, cornerRadius: Double = WindowCorners.radius) {
        self.windowID = windowID
        self.frame = frame
        self.windowNumber = windowNumber
        self.cornerRadius = cornerRadius
    }
}

/// Draw a narrow rim and a soft gradient above the focused window. The
/// panel is click-through and the mask leaves the interior transparent.
///
/// The panel exists only while a halo plays. Core Animation runs the fade and
/// the hue sweep in the render server. At the end the panel closes and its
/// layers are released. A halo on another window comes in while the old one
/// fades out. A repeat for the same window keeps the panel. When the window
/// has another frame, the halo returns to full strength from its strength now.
///
/// Some apps apply a new frame late, in steps or twice. While a halo plays,
/// it reads the bounds WindowServer shows for that one window up to 60 times a
/// second and moves with them, without restarting the fade. It ends when the
/// window closes, is hidden or minimized, or leaves the desktop.
@MainActor
public final class FocusHaloController {
    static let signposter = OSSignposter(subsystem: "com.lmckarma.BetterTile", category: "Motion")

    /// Whether the panel appears in screenshots and screen recordings.
    public var showsInScreenRecordings = false
    /// The color of the next halo.
    public var color = FocusEffectColor.blue
    /// Reduce Motion plays a plain fade without the hue sweep.
    public var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// The screen scale for a frame in AppKit coordinates.
    var backingScale: @MainActor (CGRect) -> CGFloat = { frame in
        func overlap(_ screen: NSScreen) -> CGFloat {
            let shared = screen.frame.intersection(frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        let screen = NSScreen.screens.max { overlap($0) < overlap($1) }
        return screen?.backingScaleFactor ?? 2
    }
    var mainScreenFrame: @MainActor () -> CGRect? = { NSScreen.screens.first?.frame }
    var makePanel: @MainActor (CGRect) -> NSPanel = { FocusHaloController.makeDefaultPanel($0) }
    var orderAbove: @MainActor (NSPanel, Int) -> Void = { panel, windowNumber in panel.order(.above, relativeTo: windowNumber) }
    /// What WindowServer shows for a window number now. Nil when it is gone.
    var liveWindow: @MainActor (Int) -> LiveWindow? = { LiveWindow(number: $0) }
    /// False in tests, which call `followWindow()` themselves.
    var usesDisplayLink = true

    /// The window whose halo plays now.
    public var playingWindowID: WindowID? { playingTarget?.windowID }
    public private(set) var playingTarget: FocusHaloTarget?
    private(set) var panel: NSPanel?
    private(set) var glowLayer: CALayer?
    private(set) var gradientLayer: CAGradientLayer?
    private(set) var edgeLayer: CALayer?
    private(set) var endTask: Task<Void, Never>?
    /// The caller's target. `playingTarget` holds the frame on screen now.
    private var requestedTarget: FocusHaloTarget?
    /// The window whose hidden panel waits for its Glide to land.
    private var preparedNumber: Int?
    /// What the layers were last arranged for. A move alone changes none of them.
    private struct Layout: Equatable {
        var size: BTSize
        var radius: Double
    }
    private var layout: Layout?
    /// The newest mask. Nearly every window uses the same one, so the 80 KB
    /// stay for the next halo.
    private var mask: (shape: FocusHaloMask.Shape, image: CGImage?)?
    private var link: CADisplayLink?
    var isFollowing: Bool { link != nil }
    private var wasOnScreen = false
    private var signpost: OSSignpostIntervalState?
    private let clock: BetterTileClock

    public init(clock: BetterTileClock = .live) {
        self.clock = clock
    }

    /// Plays a halo around `target`. The caller has confirmed native focus.
    /// - Parameter elapsed: How long the halo already played on a moving
    ///   picture of the window.
    public func show(_ target: FocusHaloTarget, elapsed: TimeInterval = 0) {
        guard elapsed >= 0, elapsed < FocusHaloAppearance.duration else { return }
        if playingTarget != nil, requestedTarget == target || playingTarget == target { return }
        let isPrepared = playingTarget == nil && preparedNumber == target.windowNumber
        let continues = playingTarget?.windowNumber == target.windowNumber
        if !isPrepared, !continues { leave() }
        guard target.windowNumber > 0, !target.frame.isEmpty, mainScreenFrame() != nil else { return leave() }
        // An app can report a new frame before its window shows it.
        var shown = target
        if let live = liveWindow(target.windowNumber), live.isOnScreen, !live.frame.isEmpty {
            shown.frame = live.frame
            wasOnScreen = true
        }
        if signpost == nil { signpost = Self.signposter.beginInterval("FocusHalo") }
        if !isPrepared, !continues { open() }
        guard let panel, let view = panel.contentView, let glowLayer, let gradientLayer, let edgeLayer else { return end() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        requestedTarget = target
        playingTarget = shown
        place(shown)
        Self.fade(edgeLayer, strength: FocusHaloAppearance.peakOpacity, elapsed: elapsed, from: Self.strength(of: edgeLayer))
        // A sweep that already turns goes on. A new one would jump back.
        Self.animate(glow: glowLayer, gradient: gradientLayer, sweeps: !continues && !reduceMotion(), elapsed: elapsed)
        glowLayer.isHidden = false
        edgeLayer.isHidden = false
        CATransaction.commit()
        if !isPrepared { orderAbove(panel, target.windowNumber) }
        // Reads of the focus can follow. The rise runs on the clock and must not wait for them.
        CATransaction.flush()
        preparedNumber = nil
        startFollowing(view)
        end(after: FocusHaloAppearance.duration - elapsed)
    }

    /// Opens the hidden panel for a halo that plays on a moving picture of
    /// the window first. A new panel draws one refresh late; this one can
    /// replace the picture's edge at once. It closes itself when no halo
    /// follows.
    public func prepare(_ target: FocusHaloTarget) {
        leave()
        guard target.windowNumber > 0, !target.frame.isEmpty, mainScreenFrame() != nil else { return }
        open()
        guard let panel else { return }
        // AppKit owns the view's layer and shows it again, so hide its sublayers.
        glowLayer?.isHidden = true
        edgeLayer?.isHidden = true
        place(target)
        preparedNumber = target.windowNumber
        orderAbove(panel, target.windowNumber)
        end(after: FocusHaloAppearance.duration)
    }

    private func open() {
        let panel = makePanel(.zero)
        panel.sharingType = OverlayCapturePolicy.sharingType(showsInRecordings: showsInScreenRecordings)
        let view = NSView()
        view.wantsLayer = true
        view.layerContentsRedrawPolicy = .never
        panel.contentView = view
        let (glow, gradient) = Self.makeGlow(color)
        let edge = Self.makeEdge(scale: 2, color: color)
        view.layer?.addSublayer(glow)
        view.layer?.addSublayer(edge)
        self.panel = panel
        glowLayer = glow
        gradientLayer = gradient
        edgeLayer = edge
    }

    private func end(after seconds: TimeInterval) {
        endTask?.cancel()
        endTask = Task { @MainActor [weak self, clock] in
            try? await clock.sleep(for: .seconds(seconds) + .milliseconds(50))
            guard !Task.isCancelled else { return }
            self?.end()
        }
    }

    /// Puts the panel and its layers around the target's frame. The fade and
    /// the sweep that play on the layers continue.
    private func place(_ target: FocusHaloTarget) {
        guard let panel, let glowLayer, let gradientLayer, let edgeLayer, let mainFrame = mainScreenFrame() else { return }
        let rect = CoordinateConverter.toAppKit(
            FocusHaloAppearance.panelRect(around: target.frame), mainScreenFrame: mainFrame
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if panel.frame != rect { panel.setFrame(rect, display: false) }
        edgeLayer.contentsScale = backingScale(rect)
        let layout = Layout(size: target.frame.size, radius: target.cornerRadius)
        guard layout != self.layout else { return }
        self.layout = layout
        let bounds = CGRect(origin: .zero, size: rect.size)
        Self.positionGlow(glowLayer, gradient: gradientLayer, size: rect.size)
        let shape = FocusHaloMask.Shape(window: target.frame.size, radius: target.cornerRadius)
        if shape != mask?.shape { mask = (shape, FocusHaloMask.make(shape)) }
        glowLayer.mask?.contents = mask?.image
        glowLayer.mask?.contentsCenter = shape.center(in: target.frame.size)
        let inset = FocusHaloAppearance.padding
        Self.positionEdge(edgeLayer, on: bounds.insetBy(dx: inset, dy: inset), radius: target.cornerRadius)
    }

    // MARK: Following the window

    /// A window as WindowServer shows it, in top-left logical points.
    struct LiveWindow: Equatable {
        var frame: BTRect
        /// False when the window is hidden, minimized or on another desktop.
        var isOnScreen: Bool
    }

    private func startFollowing(_ view: NSView) {
        guard usesDisplayLink, link == nil else { return }
        // The view's link stops when its display does. A read waits for
        // WindowServer, so a faster display gets one every second refresh.
        let link = view.displayLink(target: FocusHaloFollower(controller: self), selector: #selector(FocusHaloFollower.fire))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Compares the halo with the window on screen.
    func followWindow() {
        guard var target = playingTarget else { return }
        guard let live = liveWindow(target.windowNumber) else { return end() }
        guard live.isOnScreen else {
            // A desktop can still be sliding in when its halo starts.
            if wasOnScreen { end() }
            return
        }
        wasOnScreen = true
        guard live.frame != target.frame, !live.frame.isEmpty else { return }
        target.frame = live.frame
        playingTarget = target
        place(target)
    }

    /// Ends the halo that plays, if any.
    /// - Parameter atOnce: Without the short fade, for a window that closes or
    ///   leaves its place. The outline would stay behind.
    public func cancel(atOnce: Bool = false) { atOnce ? end() : leave() }

    /// What a Glide's first picture takes over from the halo on the real window.
    var playing: (id: WindowID, panel: Int, strength: Double)? {
        guard let playingTarget, let panel, let edgeLayer else { return nil }
        return (playingTarget.windowID, panel.windowNumber, Self.strength(of: edgeLayer))
    }

    /// A picture covers the window in this many seconds and carries the halo
    /// from then on. Until then, the halo stays as strong as it is.
    func pictureCovers(after seconds: TimeInterval) {
        guard playingTarget != nil else { return }
        leave(after: seconds)
    }

    /// Lets the halo fade out on its own while another one can start.
    private func leave(after delay: TimeInterval = 0) {
        guard let panel, playingTarget != nil, let glowLayer, let edgeLayer else { return end() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [glowLayer, edgeLayer] { Self.fadeOut(layer, after: delay) }
        CATransaction.commit()
        self.panel = nil
        self.glowLayer = nil
        self.edgeLayer = nil
        gradientLayer = nil
        end()
        Task { @MainActor [clock] in
            try? await clock.sleep(for: .seconds(max(0, delay) + FocusHaloAppearance.leaveTime) + .milliseconds(20))
            Self.close(panel)
        }
    }

    private func end() {
        endTask?.cancel()
        endTask = nil
        link?.invalidate()
        link = nil
        wasOnScreen = false
        panel.map(Self.close)
        glowLayer?.removeAllAnimations()
        gradientLayer?.removeAllAnimations()
        edgeLayer?.removeAllAnimations()
        glowLayer = nil
        gradientLayer = nil
        edgeLayer = nil
        preparedNumber = nil
        layout = nil
        panel = nil
        playingTarget = nil
        requestedTarget = nil
        if let signpost {
            Self.signposter.endInterval("FocusHalo", signpost)
            self.signpost = nil
        }
    }

    private static func close(_ panel: NSPanel) {
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    private static func makeDefaultPanel(_ frame: CGRect) -> NSPanel {
        let panel = OverlayPanel(frame: frame, defer: false)
        panel.level = .normal
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        return panel
    }

    /// The glow is soft: half a pixel per point keeps its look and cuts the
    /// GPU's fill work to a quarter or less of a full-resolution pass.
    static let glowRasterScale: CGFloat = 0.5
    /// At 30 frames a second, the fade shows its steps.
    static let frameRate = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
    static let glowStrength = 0.22
    /// How long the glow takes to join a halo that began on a moving picture.
    static let glowArrival = 0.12

    /// The glow layer, masked by the blurred halo shape, holds a conic
    /// gradient that turns for the hue sweep. Core Animation renders the
    /// masked glow off screen at `glowRasterScale` on each frame.
    static func makeGlow(_ color: FocusEffectColor = .blue) -> (CALayer, CAGradientLayer) {
        let glow = CALayer()
        glow.opacity = 0
        glow.shouldRasterize = true
        glow.rasterizationScale = glowRasterScale

        let gradient = CAGradientLayer()
        gradient.type = .conic
        gradient.colors = color.haloColors.map {
            CGColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: 1)
        }
        gradient.locations = FocusHaloAppearance.colorLocations.map { NSNumber(value: $0) }
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        // Angle zero points up, as in the mockup.
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
        glow.addSublayer(gradient)
        let mask = CALayer()
        mask.contentsScale = FocusHaloMask.scale
        glow.mask = mask
        return (glow, gradient)
    }

    private static func positionGlow(_ glow: CALayer, gradient: CAGradientLayer, size: CGSize) {
        glow.frame = CGRect(origin: .zero, size: size)
        glow.mask?.frame = glow.bounds
        // A square over the whole panel at every turn of the sweep.
        let side = ceil((size.width * size.width + size.height * size.height).squareRoot())
        gradient.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        gradient.position = CGPoint(x: size.width / 2, y: size.height / 2)
    }

    /// The moving picture and the real window use the same border. Drawing
    /// half of it inside the edge also keeps it visible against a screen edge.
    static func makeEdge(scale: CGFloat, color: FocusEffectColor = .blue, strength: Double = FocusHaloAppearance.peakOpacity,
                         from: Double = 0, after delay: TimeInterval = 0) -> CALayer {
        let edge = CALayer()
        edge.contentsScale = scale
        edge.cornerCurve = .continuous
        edge.borderWidth = FocusHaloAppearance.strokeWidth
        edge.borderColor = color.nsColor.blended(withFraction: 0.33, of: .white)?.cgColor ?? color.nsColor.cgColor
        edge.shadowColor = color.nsColor.cgColor
        edge.shadowOpacity = 0.56
        edge.shadowRadius = 3
        edge.shadowOffset = .zero
        edge.opacity = 0
        fade(edge, strength: strength, elapsed: 0, from: from, after: delay)
        return edge
    }

    static func positionEdge(_ edge: CALayer, on frame: CGRect, radius: Double) {
        let half = edge.borderWidth / 2
        edge.frame = frame.insetBy(dx: -half, dy: -half)
        edge.cornerRadius = min(max(0, radius), min(frame.width, frame.height) / 2) + half
        // The light follows the same continuous corner as the border.
        let outline = WindowCorners.outline(of: edge.bounds.insetBy(dx: half, dy: half), radius: radius)
        edge.shadowPath = outline.copy(strokingWithWidth: edge.borderWidth, lineCap: .round, lineJoin: .round, miterLimit: 1)
    }

    /// How strong a layer is on screen now.
    static func strength(of layer: CALayer) -> Double { layer.presentation().map { Double($0.opacity) } ?? 0 }

    static func fadeOut(_ layer: CALayer, after delay: TimeInterval = 0) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = strength(of: layer)
        fade.toValue = 0
        fade.beginTime = CACurrentMediaTime() + max(0, delay)
        fade.duration = FocusHaloAppearance.leaveTime
        fade.isRemovedOnCompletion = false
        fade.fillMode = .both
        layer.add(fade, forKey: "FocusHaloFade")
    }

    /// - Parameter delay: The layer's panel appears this much later. Only the
    ///   rise waits for it, so the end stays in step with the still halo.
    private static func fade(_ layer: CALayer, strength: Double, elapsed: TimeInterval, from: Double = 0,
                             after delay: TimeInterval = 0) {
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        let latest = FocusHaloAppearance.fadeStart * FocusHaloAppearance.duration - FocusHaloAppearance.riseTime
        let wait = min(max(0, delay), latest)
        fade.values = (wait > 0 ? [from] : []) + [from, strength, strength, 0]
        fade.keyTimes = ((wait > 0 ? [0] : []) + [wait / FocusHaloAppearance.duration,
                         (wait + FocusHaloAppearance.riseTime) / FocusHaloAppearance.duration,
                         FocusHaloAppearance.fadeStart, 1]).map { NSNumber(value: $0) }
        fade.timingFunctions = ((wait > 0 ? [.linear] : []) + [.easeOut, .linear, .easeOut]).map { CAMediaTimingFunction(name: $0) }
        fade.duration = FocusHaloAppearance.duration
        // Name the start. Otherwise it is the next commit, and the edge on a
        // moving picture and the still halo fade out of step.
        fade.beginTime = CACurrentMediaTime() - elapsed
        fade.isRemovedOnCompletion = false
        fade.fillMode = .forwards
        fade.preferredFrameRateRange = frameRate
        layer.add(fade, forKey: "FocusHaloFade")
    }

    static func animate(glow: CALayer, gradient: CAGradientLayer, sweeps: Bool, elapsed: TimeInterval) {
        fade(glow, strength: glowStrength, elapsed: elapsed, from: strength(of: glow))
        if elapsed > 0 {
            // The moving picture carried the rim alone. Bring the soft glow
            // in gently when the halo continues on the real window.
            let arrive = CABasicAnimation(keyPath: "opacity")
            arrive.fromValue = 0
            arrive.duration = glowArrival
            arrive.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            arrive.preferredFrameRateRange = frameRate
            gradient.add(arrive, forKey: "FocusHaloArrival")
        }
        guard sweeps else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        // Clockwise on screen, as in the mockup.
        turn.toValue = -FocusHaloAppearance.sweep * .pi / 180
        turn.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        turn.beginTime = CACurrentMediaTime() - elapsed
        turn.duration = FocusHaloAppearance.duration
        turn.isRemovedOnCompletion = false
        turn.fillMode = .forwards
        turn.preferredFrameRateRange = frameRate
        gradient.add(turn, forKey: "FocusHaloSweep")
    }
}

/// Calls the controller for each tick. A display link keeps its target, so
/// the target must not keep the controller.
@MainActor
private final class FocusHaloFollower: NSObject {
    private weak var controller: FocusHaloController?

    init(controller: FocusHaloController) { self.controller = controller }

    @objc func fire() { controller?.followWindow() }
}

extension FocusHaloController.LiveWindow {
    /// Reads one window's description. It names no other window.
    init?(number: Int) {
        guard let id = CGWindowID(exactly: number), id != 0,
              let records = CGWindowListCreateDescriptionFromArray(makeWindowServerIDArray([id])) as? [[CFString: Any]],
              let record = records.first, (record[kCGWindowNumber] as? NSNumber)?.uint32Value == id,
              let bounds = record[kCGWindowBounds] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds)
        else { return nil }
        self.init(frame: BTRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height),
                  isOnScreen: (record[kCGWindowIsOnscreen] as? NSNumber)?.boolValue == true)
    }
}

/// The soft glow's shape as a small stretchable image. Only the corners
/// differ; the middle row and column repeat, so windows of any usual size
/// share one image.
enum FocusHaloMask {
    /// The glow is drawn at half a pixel per point, so a finer mask adds nothing.
    static let scale: CGFloat = 1

    /// The window shape that an image was made for: the real size of a small
    /// window, or two corners with one point between them.
    struct Shape: Equatable {
        let width: Double
        let height: Double
        let radius: Double

        init(window: BTSize, radius: Double) {
            // The curve starts further from the corner than its radius does,
            // and the glow reaches into the window. The stretched point blends
            // with its neighbours, so two more points on each side match it.
            let curve = max(0, radius) * CALayer.cornerCurveExpansionFactor(.continuous)
            let corner = curve.rounded(.up) + FocusHaloAppearance.innerFeather + 2
            width = min(window.width, 2 * corner + 1)
            height = min(window.height, 2 * corner + 1)
            self.radius = max(0, radius)
        }

        var pointWidth: Double { width + 2 * FocusHaloAppearance.padding }
        var pointHeight: Double { height + 2 * FocusHaloAppearance.padding }

        /// The part that stretches for a window size, in unit coordinates.
        func center(in window: BTSize) -> CGRect {
            func middle(_ side: Double, _ window: Double, _ points: Double) -> (CGFloat, CGFloat) {
                window > side ? ((points - 1) / 2 / points, 1 / points) : (0, 1)
            }
            let (x, w) = middle(width, window.width, pointWidth)
            let (y, h) = middle(height, window.height, pointHeight)
            return CGRect(x: x, y: y, width: w, height: h)
        }
    }

    /// Each pixel's strength depends only on its distance to the window's
    /// true outline, so the glow is as wide at a corner as at an edge.
    static func make(_ shape: Shape) -> CGImage? {
        let width = max(1, Int((shape.pointWidth * scale).rounded(.up)))
        let height = max(1, Int((shape.pointHeight * scale).rounded(.up)))
        let outline = OutlineQuarter(shape)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        func paint(_ column: Int, _ row: Int, _ alpha: UInt8) {
            let index = (row * width + column) * 4
            // Premultiplied white: every channel equals the alpha.
            for channel in index..<index + 4 { bytes[channel] = alpha }
        }
        // The four corners are alike.
        for row in 0..<(height + 1) / 2 {
            let y = (Double(row) + 0.5) / scale - FocusHaloAppearance.padding
            for column in 0..<(width + 1) / 2 {
                let x = (Double(column) + 0.5) / scale - FocusHaloAppearance.padding
                // A square mask is alike across its diagonal too.
                if width == height, column > row { break }
                let strength = FocusHaloAppearance.glow(windowDistance: outline.signedDistance(x: x, y: y))
                let alpha = UInt8((strength * 255).rounded())
                for (x, y) in width == height ? [(column, row), (row, column)] : [(column, row)] {
                    paint(x, y, alpha)
                    paint(width - 1 - x, y, alpha)
                    paint(x, height - 1 - y, alpha)
                    paint(width - 1 - x, height - 1 - y, alpha)
                }
            }
        }
        return CGDataProvider(data: Data(bytes) as CFData).flatMap { provider in
            CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
            )
        }
    }

    /// The quarter of a window's outline around its first corner, as short
    /// straight lines. The outline is convex and all quarters are alike.
    struct OutlineQuarter {
        private struct Line {
            var x: Double, y: Double, dx: Double, dy: Double
        }

        private var lines: [Line] = []

        init(_ shape: Shape) {
            let rect = CGRect(x: 0, y: 0, width: shape.width, height: shape.height)
            let middle = CGPoint(x: rect.midX, y: rect.midY)
            var start = CGPoint.zero, last = CGPoint.zero
            func add(_ end: CGPoint) {
                let line = Line(x: last.x, y: last.y, dx: end.x - last.x, dy: end.y - last.y)
                if min(last.x, end.x) < middle.x, min(last.y, end.y) < middle.y, hypot(line.dx, line.dy) > 1e-6 {
                    // Turn every line the same way around the middle.
                    let side = line.dx * (middle.y - line.y) - line.dy * (middle.x - line.x)
                    lines.append(side >= 0 ? line : Line(x: end.x, y: end.y, dx: -line.dx, dy: -line.dy))
                }
                last = end
            }
            WindowCorners.outline(of: rect, radius: shape.radius).flattened(threshold: 0.05).applyWithBlock { element in
                switch element.pointee.type {
                case .moveToPoint: start = element.pointee.points[0]; last = start
                case .addLineToPoint: add(element.pointee.points[0])
                case .closeSubpath: add(start)
                default: break
                }
            }
        }

        /// Negative inside the window, positive outside.
        func signedDistance(x: Double, y: Double) -> Double {
            var nearest = Double.infinity
            var isInside = true
            for line in lines {
                let px = x - line.x, py = y - line.y
                if line.dx * py - line.dy * px < 0 { isInside = false }
                let along = min(1, max(0, (px * line.dx + py * line.dy) / (line.dx * line.dx + line.dy * line.dy)))
                let ex = px - along * line.dx, ey = py - along * line.dy
                nearest = min(nearest, ex * ex + ey * ey)
            }
            return isInside ? -nearest.squareRoot() : nearest.squareRoot()
        }
    }
}
