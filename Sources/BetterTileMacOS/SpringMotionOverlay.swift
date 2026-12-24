import AppKit
import BetterTileCore
import QuartzCore

/// A display as Spring motion sees it, in BetterTile's top-left points.
public struct SpringMotionDisplay: Equatable, Sendable {
    public var id: CGDirectDisplayID
    public var frame: BTRect
    public var scale: Double
    public var maximumFramesPerSecond: Int

    public init(id: CGDirectDisplayID, frame: BTRect, scale: Double, maximumFramesPerSecond: Int) {
        self.id = id
        self.frame = frame
        self.scale = scale
        self.maximumFramesPerSecond = maximumFramesPerSecond
    }

    @MainActor
    public static func current() -> [SpringMotionDisplay] {
        let screens = NSScreen.screens
        guard let mainFrame = screens.first?.frame else { return [] }
        return screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return SpringMotionDisplay(
                id: number.uint32Value,
                frame: CoordinateConverter.toTopLeft(screen.frame, mainScreenFrame: mainFrame),
                scale: screen.backingScaleFactor,
                maximumFramesPerSecond: max(1, screen.maximumFramesPerSecond)
            )
        }
    }

    /// The display that holds the centre of `rect`, or else the one it overlaps most.
    static func display(for rect: BTRect, in displays: [SpringMotionDisplay]) -> SpringMotionDisplay? {
        let centre = BTPoint(x: rect.midX, y: rect.midY)
        if let holder = displays.first(where: { $0.frame.contains(centre) }) { return holder }
        return displays.max { lhs, rhs in
            (lhs.frame.intersection(rect)?.area ?? 0) < (rhs.frame.intersection(rect)?.area ?? 0)
        }
    }
}

/// The click-through panel that shows the pictures of one motion.
///
/// A window's picture is never scaled. It stays at its natural size, pinned to
/// the top-left corner of a shell that flies. A smaller shell clips it. A
/// larger shell repeats one quiet row and column near the far edges, so the
/// title bar, the text and the window's edges keep their shape. The new
/// content fades in over the old picture as soon as a picture of it exists.
///
/// Core Animation plays the flight in the window server's render process. It
/// keeps its pace while the main thread waits for other applications.
///
/// Stationary crops hide the real destinations. The rest of each source shows
/// the live desktop.
@MainActor
final class SpringMotionOverlay {
    struct Window {
        var id: WindowID
        var number: CGWindowID
        var radius: Double
    }

    // AppKit sets the hosting layer's direction when the view joins its
    // panel. Match Core's top-left points at the view boundary.
    private final class PictureView: NSView {
        override var isFlipped: Bool { true }
    }

    /// The shell carries the shadow and the focus edge. The clip inside it
    /// cuts the pictures to the window's shape.
    @MainActor private final class Shell {
        let window: Window
        let layer = CALayer()
        let clip = CALayer()
        var pictures: [(layer: CALayer, natural: CGSize, opaqueAt: CFTimeInterval)] = []
        var edge: CALayer?
        /// The steady focus border, under the halo's edge.
        var border: (layer: CALayer, look: FocusBorderLook, inset: @MainActor (BTRect) -> Double)?

        init(_ window: Window) {
            self.window = window
            for layer in [layer, clip] { layer.anchorPoint = .zero }
            clip.cornerCurve = .continuous
            clip.masksToBounds = true
            layer.addSublayer(clip)
        }
    }

    /// Picture shadows: a path, so the shadow costs no offscreen pass.
    static let shadowOpacity: Float = 0.3
    static let shadowRadius = 18.0
    static let shadowOffset = 10.0
    /// How long new content takes to cover the old picture.
    static let revealTime = 0.12
    static let backgroundRevealTime = 0.06
    /// How long a landed motion takes to hand over to the real windows. The
    /// shadow and any late drawing change softly.
    static let liftTime = 0.1

    let panel: NSPanel
    let region: BTRect
    let display: SpringMotionDisplay
    private let root = CALayer()
    private let shells: [Shell]
    private let picture: WindowPicture
    private let holes: [BTRect]
    /// What the moving windows left behind, once there is a picture of it.
    private var background: WindowPicture?
    private var covers: [CALayer] = []
    private var layers: [CALayer] = []
    private var targets: [WindowID: BTRect]
    private var path = SpringMotionPath(frames: [:], duration: 0)
    private var begin: CFTimeInterval = 0
    private let framesPerSecond: Float
    /// How dark the desktop behind the focused window is, or becomes. A part
    /// that this picture adds later joins the same change.
    private struct Dimming {
        var from = 0.0
        var to: Double
        var begin: CFTimeInterval = 0
        var duration = 0.0
        var timing = CAMediaTimingFunctionName.linear
        var isOver: Bool { CACurrentMediaTime() >= begin + duration }
    }
    private var dimming: Dimming
    private var needsShades: Bool { dimming.to > 0 || !dimming.isOver }
    /// The dark layers of this picture.
    private var shades: [CALayer] = []
    /// The focused window when it does not fly. It stays bright.
    private var bright: (frame: BTRect, radius: Double)?

    /// The panel's window number, to leave it out of later pictures.
    var number: CGWindowID? { CGWindowID(exactly: panel.windowNumber) }

    /// - Parameter windows: In front-to-back order.
    init(picture: WindowPicture, windows: [Window], targets: [WindowID: BTRect], display: SpringMotionDisplay,
         framesPerSecond: Int, mainScreenFrame: CGRect, dimming: Double = 0, focused: WindowID? = nil,
         outline: (frame: BTRect, radius: Double)? = nil) {
        self.picture = picture
        self.display = display
        self.targets = targets
        self.framesPerSecond = Float(framesPerSecond)
        self.dimming = Dimming(to: dimming)
        bright = windows.contains { $0.id == focused } ? nil : outline
        region = picture.shot.region
        shells = windows.map(Shell.init)
        holes = SpringMotionCover.holes(from: windows.compactMap { picture.crops[$0.number]?.frame }, to: Array(targets.values))
        panel = Self.makePanel()
        panel.contentView = PictureView(frame: .zero)
        root.masksToBounds = true
        panel.contentView?.layer = root
        panel.contentView?.wantsLayer = true
        panel.setFrame(CoordinateConverter.toAppKit(region, mainScreenFrame: mainScreenFrame), display: false)
        unanimated {
            for part in SpringMotionCover.stationaryParts(in: region, holes: holes) {
                layers.append(add(picture, part: part, at: -3))
            }
            cover(targets)
            for (index, shell) in shells.enumerated() {
                shell.layer.zPosition = Double(shells.count - index)
                shell.layer.shadowColor = NSColor.black.cgColor
                shell.layer.shadowOpacity = Self.shadowOpacity
                shell.layer.shadowRadius = Self.shadowRadius
                shell.layer.shadowOffset = CGSize(width: 0, height: Self.shadowOffset)
                root.addSublayer(shell.layer)
                addPicture(picture, to: shell)
                if needsShades, shell.window.id != focused { shade(shell) }
            }
        }
    }

    private func shade(_ shell: Shell) {
        let shade = plainShade()
        shade.frame = CGRect(x: 0, y: 0, width: region.size.width * 2, height: region.size.height * 2)
        shade.zPosition = 1
        shell.clip.addSublayer(shade)
        shades.append(shade)
    }

    private func shade(_ layer: CALayer, over part: BTRect) {
        let shade = shade(over: part)
        shade.frame = layer.bounds
        // The bright window can reach outside this part.
        layer.masksToBounds = true
        layer.addSublayer(shade)
        shades.append(shade)
    }

    /// The desktop around this picture became darker. Follow it.
    func darken(to dimming: Double, focused: WindowID?, outline: (frame: BTRect, radius: Double)?) {
        guard self.dimming.to == 0, dimming > 0 else { return }
        // It can still fade out from the action before.
        let from = self.dimming.isOver ? 0 : strength
        self.dimming = Dimming(from: from, to: dimming, begin: CACurrentMediaTime(),
                               duration: FocusFrameController.fadeTime, timing: .easeOut)
        bright = shells.contains { $0.window.id == focused } ? nil : outline
        unanimated {
            shades.forEach { $0.removeFromSuperlayer() }
            shades = []
            for layer in layers + covers {
                shade(layer, over: BTRect(x: region.minX + layer.frame.minX, y: region.minY + layer.frame.minY,
                                          width: layer.frame.width, height: layer.frame.height))
            }
            for shell in shells where shell.window.id != focused { shade(shell) }
        }
    }

    /// The pictures come without BetterTile's own panels. Darken the still
    /// parts like the real desktop around them.
    private func plainShade() -> CALayer {
        let shade = CALayer()
        shade.anchorPoint = .zero
        shade.backgroundColor = .black
        play(dimming, on: shade)
        return shade
    }

    private func play(_ change: Dimming, on shade: CALayer) {
        shade.opacity = Float(change.to)
        guard !change.isOver else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = change.from
        fade.toValue = change.to
        fade.beginTime = change.begin
        fade.duration = change.duration
        fade.fillMode = .backwards
        fade.timingFunction = CAMediaTimingFunction(name: change.timing)
        fade.isRemovedOnCompletion = false
        shade.add(fade, forKey: "opacity")
    }

    /// How dark this picture is on screen now.
    private var strength: Double {
        let undrawn = dimming.isOver ? dimming.to : dimming.from
        return shades.first?.presentation().map { Double($0.opacity) } ?? undrawn
    }

    private func shade(over part: BTRect) -> CALayer {
        guard let bright, part.intersection(bright.frame) != nil else { return plainShade() }
        let shade = CAShapeLayer(), path = CGMutablePath()
        path.addRect(CGRect(x: 0, y: 0, width: part.size.width, height: part.size.height))
        path.addPath(WindowCorners.outline(of: Self.local(bright.frame, in: part), radius: bright.radius))
        shade.anchorPoint = .zero
        shade.path = path
        shade.fillRule = .evenOdd
        shade.fillColor = .black
        play(dimming, on: shade)
        return shade
    }

    /// Carries the steady border of the focused window.
    func carry(_ look: FocusBorderLook, on id: WindowID, inset: @escaping @MainActor (BTRect) -> Double) {
        guard let shell = shells.first(where: { $0.window.id == id }) else { return }
        unanimated {
            let layer = FocusBorderDrawing.make(look, scale: display.scale, isFlipped: true)
            shell.border = (layer, look, inset)
            shell.layer.addSublayer(layer)
        }
    }

    /// Another window has the border now, or none has.
    func focusMoved(to id: WindowID?) {
        unanimated {
            for shell in shells where shell.window.id != id {
                if let layer = shell.border?.layer, layer.opacity > 0 { fadeOut(layer, for: FocusFrameController.pauseTime) }
            }
        }
    }

    /// False as soon as the dimming starts to go.
    var isDimmed: Bool { dimming.to > 0 }

    /// The desktop's own dimming is above this picture now, or went away.
    /// Together with the picture's dimming it would be wrong.
    func dropDimming(for seconds: Double = SpringMotionOverlay.liftTime) {
        guard isDimmed else { return }
        // The desktop's dimming comes above this picture up to a frame
        // later. Without a slow start, the picture would flash until then.
        fadeDimming(from: strength, for: seconds, seconds == Self.liftTime ? .easeIn : .linear)
    }

    /// The desktop's dimming was already going when this picture opened.
    func fadeDimming(from strength: Double, for seconds: Double, _ timing: CAMediaTimingFunctionName = .linear) {
        dimming = Dimming(from: strength, to: 0, begin: CACurrentMediaTime(), duration: seconds, timing: timing)
        unanimated { for shade in shades { play(dimming, on: shade) } }
    }

    private func fadeOut(_ layer: CALayer, for seconds: Double) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
        fade.duration = seconds
        fade.isRemovedOnCompletion = false
        layer.opacity = 0
        layer.add(fade, forKey: "opacity")
    }

    private func unanimated(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    /// A still crop of the area, in place.
    private func add(_ picture: WindowPicture, part: BTRect, at position: CGFloat) -> CALayer {
        let layer = CALayer()
        layer.zPosition = position
        layer.frame = Self.local(part, in: region)
        layer.contents = picture.surface
        layer.contentsRect = Self.contentsRect(SpringMotionCover.unitRect(of: part, in: picture.shot.region))
        layer.contentsScale = picture.scale
        layer.contentsGravity = .resize
        if needsShades { shade(layer, over: part) }
        root.addSublayer(layer)
        return layer
    }

    /// Hide the real windows at their destinations. Where a destination
    /// meets a hole, the background fills it. Until there is one, the
    /// original pixels do. They have the real window's round corners, or old
    /// content would show outside the corners of a landing picture.
    private func cover(_ targets: [WindowID: BTRect]) {
        covers.forEach(Self.release)
        shades.removeAll { $0.superlayer?.superlayer == nil }
        covers = shells.flatMap { shell -> [CALayer] in
            guard let target = targets[shell.window.id] else { return [] }
            return holes.compactMap { $0.intersection(target)?.intersection(region) }.map { part in
                let layer = add(background ?? picture, part: part, at: -2), shape = CALayer()
                shape.frame = Self.local(target, in: part)
                shape.backgroundColor = .black
                shape.cornerCurve = .continuous
                shape.cornerRadius = radius(of: shell, at: shape.frame.size)
                layer.mask = shape
                return layer
            }
        }
    }

    private func addPicture(_ picture: WindowPicture, to shell: Shell, opaqueAt: CFTimeInterval = 0) {
        guard let crop = picture.crops[shell.window.number] else { return }
        let layer = CALayer()
        layer.anchorPoint = .zero
        layer.contents = picture.surface
        layer.contentsRect = Self.contentsRect(SpringMotionCover.unitRect(of: crop.frame, in: picture.shot.region))
        layer.contentsScale = picture.scale
        layer.contentsCenter = crop.center
        layer.contentsGravity = .resize
        layer.bounds = CGRect(x: 0, y: 0, width: crop.frame.size.width, height: crop.frame.size.height)
        shell.clip.addSublayer(layer)
        shell.pictures.append((layer, layer.bounds.size, opaqueAt))
    }

    /// macOS shows a new panel a few refreshes after it is ordered in. A
    /// flight that started at once would be half over in its first visible
    /// frame. Measured at 60 Hz: 26 to 65 % without a wait, usually 2 to 13 %
    /// with four refreshes. A faster display is untested, so it gets 50 ms.
    static func appearTime(at framesPerSecond: Int) -> Double {
        Double(appearSteps(at: framesPerSecond)) / SpringMotionPath.rate
    }
    /// The same time as whole samples of a flight.
    static func appearSteps(at framesPerSecond: Int) -> Int {
        Int((max(0.05, 4 / Double(max(30, framesPerSecond))) * SpringMotionPath.rate - 1e-6).rounded(.up))
    }
    /// When the panel can be seen, on Core Animation's clock.
    private(set) var appears = 0.0
    /// What the windows still do in the motion that this one replaces.
    private var lead: (path: SpringMotionPath, begin: CFTimeInterval)?

    /// The older panel stays visible until this one appears, and its motion
    /// goes on. Play the same way here until then, so the change has no jump
    /// and no pause.
    func take(over path: SpringMotionPath) {
        let now = CACurrentMediaTime()
        lead = (path, now)
        appears = now + path.duration
    }

    func show(above numbers: Set<CGWindowID>) {
        defer { if lead == nil { appears = CACurrentMediaTime() + Self.appearTime(at: Int(framesPerSecond)) } }
        let anchor: CGWindowID?
        if numbers.count == 1 {
            anchor = numbers.first
        } else {
            let stack = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[CFString: Any]]
            anchor = stack?.lazy.compactMap { ($0[kCGWindowNumber] as? NSNumber)?.uint32Value }.first(where: numbers.contains)
        }
        guard let anchor else { return }
        panel.order(.above, relativeTo: Int(anchor))
    }

    /// Holds the pictures at the given frames.
    func place(_ frames: [WindowID: BTRect]) {
        fly(SpringMotionPath(frames: frames.mapValues { [$0] }, duration: 0), to: nil)
    }

    /// Plays a flight from now, or from when the panel can be seen. It
    /// replaces the previous one.
    /// - Returns: The seconds until it starts.
    @discardableResult
    func fly(_ path: SpringMotionPath, to targets: [WindowID: BTRect]?) -> Double {
        let now = CACurrentMediaTime()
        let start = max(now, appears)
        if let lead, now < appears {
            self.path = lead.path.followed(by: path)
            begin = lead.begin
        } else {
            self.path = path
            begin = start
        }
        unanimated {
            if let targets {
                self.targets = targets
                cover(targets)
            }
            shells.forEach(animate)
        }
        return start - now
    }

    private func animate(_ shell: Shell) {
        guard let frames = path.frames[shell.window.id]?.map(pixelAligned) else { return }
        let sizes = frames.map(\.size)
        play(shell.layer, "position", frames.map { NSValue(point: $0.origin) })
        for layer in [shell.layer, shell.clip] { play(layer, "bounds", sizes.map(Self.bounds)) }
        play(shell.clip, "cornerRadius", sizes.map { radius(of: shell, at: $0) as NSNumber })
        play(shell.layer, "shadowPath", sizes.map { size in
            let radius = radius(of: shell, at: size)
            return CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: radius, cornerHeight: radius, transform: nil)
        })
        for picture in shell.pictures { extend(picture, to: sizes) }
        if let border = shell.border {
            let real = path.frames[shell.window.id] ?? []
            surround(shell, with: border.layer, sizes: sizes) { index, size in
                FocusBorderDrawing.position(border.layer, look: border.look, on: CGRect(origin: .zero, size: size),
                                            radius: self.radius(of: shell, at: size), inset: border.inset(real[index]))
            }
        }
        if let edge = shell.edge { surround(shell, with: edge, sizes: sizes) }
    }

    /// The natural size, or the shell's where that is larger. Only the quiet
    /// row and column of the picture grow.
    private func extend(_ picture: (layer: CALayer, natural: CGSize, opaqueAt: CFTimeInterval), to sizes: [CGSize]) {
        play(picture.layer, "bounds", sizes.map {
            Self.bounds(CGSize(width: max(picture.natural.width, $0.width), height: max(picture.natural.height, $0.height)))
        })
    }

    /// The halo code positions the edge for one size. Record what it sets at
    /// each size of the flight, whatever layers it uses.
    private func surround(_ shell: Shell, with edge: CALayer, sizes: [CGSize],
                          position: ((Int, CGSize) -> Void)? = nil) {
        func tree(_ layer: CALayer) -> [CALayer] {
            [layer] + (layer.mask.map(tree) ?? []) + (layer.sublayers ?? []).flatMap(tree)
        }
        let parts = tree(edge)
        let keys = ["position", "bounds", "cornerRadius", "shadowPath", "path"]
        var values = parts.map { part in keys.map { key in (key: key, values: key == "path" && !(part is CAShapeLayer) ? nil : [Any]()) } }
        for (index, size) in sizes.enumerated() {
            if let position {
                position(index, size)
            } else {
                FocusHaloController.positionEdge(edge, on: CGRect(origin: .zero, size: size), radius: radius(of: shell, at: size))
            }
            for (index, part) in parts.enumerated() {
                for key in values[index].indices {
                    if let value = part.value(forKey: values[index][key].key) { values[index][key].values?.append(value) }
                }
            }
        }
        for (part, tracks) in zip(parts, values) {
            for track in tracks {
                if let values = track.values, values.count == sizes.count { play(part, track.key, values) }
            }
        }
    }

    /// Sets the last value and plays the way to it.
    private func play(_ layer: CALayer, _ key: String, _ values: [Any]) {
        layer.removeAnimation(forKey: key)
        guard let last = values.last, let first = values.first else { return }
        layer.setValue(last, forKey: key)
        guard path.duration > 0, values.contains(where: { !($0 as AnyObject).isEqual(first) }) else { return }
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.duration = path.duration
        animation.beginTime = begin
        animation.fillMode = .backwards
        animation.calculationMode = .linear
        // It ends at the layer's own value and goes away with the layer.
        animation.isRemovedOnCompletion = false
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, framesPerSecond), maximum: framesPerSecond, preferred: framesPerSecond)
        layer.add(animation, forKey: key)
    }

    /// Covers the old content with the new one, at its natural size.
    func reveal(_ picture: WindowPicture, for ids: Set<WindowID>) {
        let now = CACurrentMediaTime()
        unanimated {
            for shell in shells where ids.contains(shell.window.id) {
                // Pictures under an opaque one are no longer visible.
                if let top = shell.pictures.lastIndex(where: { $0.opaqueAt <= now }), top > 0 {
                    shell.pictures[..<top].forEach { Self.release($0.layer) }
                    shell.pictures.removeSubrange(..<top)
                }
                addPicture(picture, to: shell, opaqueAt: now + Self.revealTime)
                guard let added = shell.pictures.last else { continue }
                extend(added, to: (path.frames[shell.window.id] ?? []).map { pixelAligned($0).size })
                fadeIn(added.layer, for: Self.revealTime, at: now)
            }
        }
    }

    /// Replaces the original pixels between the moving windows.
    func revealBackground(_ picture: WindowPicture) {
        background = picture
        unanimated {
            let original = covers
            covers = []
            cover(targets)
            for layer in covers {
                layer.zPosition = -1
                fadeIn(layer, for: Self.backgroundRevealTime, at: CACurrentMediaTime())
            }
            // The original stays opaque below until the next change.
            layers += original
        }
    }

    private func fadeIn(_ layer: CALayer, for duration: Double, at begin: CFTimeInterval) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = duration
        fade.beginTime = begin
        fade.fillMode = .backwards
        fade.isRemovedOnCompletion = false
        layer.add(fade, forKey: "opacity")
    }

    /// The window that carries the halo, and how strong it is now.
    var halo: (id: WindowID, strength: Double)? {
        shells.lazy.compactMap { shell in shell.edge.map { (shell.window.id, FocusHaloController.strength(of: $0)) } }.first
    }

    /// Keep the edge in the shell's coordinates. Translation is automatic.
    /// A window that has an edge gets the new one at the same strength.
    /// - Parameter strength: Set for a halo that continues here. It becomes no
    ///   stronger.
    func highlight(_ id: WindowID, color: FocusEffectColor = .blue, continuing strength: Double? = nil) {
        guard let shell = shells.first(where: { $0.window.id == id }) else { return removeHighlight() }
        unanimated {
            let old = shell.edge
            shell.edge = nil
            removeHighlight()
            let edge = FocusHaloController.makeEdge(
                scale: display.scale, color: color, strength: strength ?? FocusHaloAppearance.peakOpacity,
                from: strength ?? old.map(FocusHaloController.strength) ?? 0,
                // Before that, the rise would be over in the first visible frame.
                after: old == nil && strength == nil ? appears - CACurrentMediaTime() : 0
            )
            old?.removeFromSuperlayer()
            shell.edge = edge
            shell.layer.addSublayer(edge)
            surround(shell, with: edge, sizes: (path.frames[id] ?? []).map { pixelAligned($0).size })
        }
    }

    /// The edge fades out. Its layer goes with the overlay.
    func removeHighlight() {
        unanimated {
            for shell in shells {
                shell.edge.map { FocusHaloController.fadeOut($0) }
                shell.edge = nil
            }
        }
    }

    /// Stays until the other overlay starts its own way, and then hides.
    /// - Returns: The seconds until then.
    func vanish(as next: SpringMotionOverlay) -> Double {
        let now = CACurrentMediaTime(), left = max(0, next.appears - now)
        unanimated {
            root.opacity = 0
            guard left > 0 else { return }
            let hold = CABasicAnimation(keyPath: "opacity")
            hold.fromValue = 1
            hold.toValue = 1
            hold.beginTime = now
            hold.duration = left
            hold.fillMode = .backwards
            hold.isRemovedOnCompletion = false
            root.add(hold, forKey: "opacity")
        }
        return left
    }

    /// Fades to the real windows below. The caller closes the overlay after
    /// `liftTime`.
    func lift() {
        unanimated {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.duration = Self.liftTime
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            root.opacity = 0
            root.add(fade, forKey: "opacity")
        }
    }

    /// Removes the panel, every layer and every surface reference.
    func close() {
        guard panel.contentView != nil else { return }
        unanimated {
            (layers + covers + shells.flatMap { $0.pictures.map(\.layer) }).forEach(Self.release)
            layers = []
            covers = []
            shades = []
            for shell in shells {
                shell.pictures = []
                shell.border?.layer.removeFromSuperlayer()
                shell.border = nil
                shell.edge?.removeFromSuperlayer()
                shell.edge = nil
                shell.layer.removeFromSuperlayer()
            }
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
    }

    private static func release(_ layer: CALayer) {
        layer.contents = nil
        layer.removeFromSuperlayer()
    }

    private func radius(of shell: Shell, at size: CGSize) -> Double {
        min(max(0, shell.window.radius), min(size.width, size.height) / 2)
    }

    /// Whole device pixels keep pictures sharp and shared edges together.
    private func pixelAligned(_ frame: BTRect) -> CGRect {
        func aligned(_ value: Double) -> Double { (value * display.scale).rounded() / display.scale }
        let left = aligned(frame.minX - region.minX), top = aligned(frame.minY - region.minY)
        return CGRect(x: left, y: top, width: aligned(frame.maxX - region.minX) - left,
                      height: aligned(frame.maxY - region.minY) - top)
    }

    private static func bounds(_ size: CGSize) -> NSValue { NSValue(rect: CGRect(origin: .zero, size: size)) }

    /// `contentsRect` for a part measured from the top left. A surface's first
    /// row is its top, and contents rectangles count from the first row.
    static func contentsRect(_ part: BTRect) -> CGRect {
        CGRect(x: part.minX, y: part.minY, width: part.size.width, height: part.size.height)
    }

    static func local(_ rect: BTRect, in region: BTRect) -> CGRect {
        CGRect(x: rect.minX - region.minX, y: rect.minY - region.minY,
               width: rect.size.width, height: rect.size.height)
    }

    private static func makePanel() -> NSPanel {
        let panel = OverlayPanel()
        // This panel can contain another app's window. It must never
        // opt into sharing when the user records BetterTile's own controls.
        panel.sharingType = .none
        panel.isReleasedWhenClosed = false
        panel.level = .normal
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.animationBehavior = .none
        panel.alphaValue = 1
        panel.collectionBehavior = [.moveToActiveSpace, .transient, .ignoresCycle]
        return panel
    }
}
