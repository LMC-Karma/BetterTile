import AppKit
import BetterTileCore
import QuartzCore

/// What a Glide needs to know about the steady focus effects. The moving
/// picture carries the border, and its still parts stay as dark as the
/// desktop around them.
@MainActor
public protocol GlideFocusEffects: AnyObject {
    var focusedWindowID: WindowID? { get }
    /// The focused window's place on screen and its corner radius.
    var focusedOutline: (frame: BTRect, radius: Double)? { get }
    /// The border panel, or else the window that the dimming is behind, and
    /// dimming that still fades out. A picture goes above every effect when it
    /// goes above these windows.
    var frontNumbers: Set<CGWindowID> { get }
    func border(for id: WindowID) -> FocusBorderLook?
    /// How far the border reaches into the window at this frame.
    func borderInset(at frame: BTRect) -> Double
    /// The opacity of the dimming on a display.
    func dimming(on display: CGDirectDisplayID) -> Double
    /// The strength of dimming that fades out, and the seconds until it is gone.
    func leavingDimming(on display: CGDirectDisplayID) -> (strength: Double, seconds: Double)?
    /// Whether the dimming on a display is above this picture on screen, or
    /// is gone. Until then the picture needs its own.
    func dimmingLeft(_ picture: Int, on display: CGDirectDisplayID) -> Bool
    /// The picture shows the window from this moment on Core Animation's clock.
    /// It has the border too, unless a drag hid it.
    func glideBegan(with id: WindowID, at time: CFTimeInterval)
    /// Tells the newest picture that the focus moved to another window, or that
    /// the effects ended. The picture cannot see that by itself.
    var pictureFocusMoved: (@MainActor (WindowID?) -> Void)? { get set }
    /// Asks the newest picture to compare its place with the dimming's.
    /// Returns false while the picture still needs its own dimming.
    var pictureOrderChanged: (@MainActor () -> Bool)? { get set }
    /// Tells the newest picture that the desktop around it became darker.
    var dimmingOpened: (@MainActor () -> Void)? { get set }
    /// How long the dimming takes to go when it leaves a picture.
    var dimmingFade: Double { get }
    /// The real window is visible again.
    func glideEnded()
    /// A picture without the focused window opened. The border stays visible
    /// above it, unless the focus moves to a window that flies in the picture.
    func keepBorder(above number: Int, unlessOn flying: Set<WindowID>)
    /// That picture's panel is gone.
    func pictureClosed(_ number: Int)
}

/// Draws the focus effects apart from the halo: a border around the focused
/// window, and a dark layer behind it that stays or goes after a moment.
///
/// All panels are click-through. The border's panel goes just above the
/// focused window and a dimming panel for each display just below it, so
/// everything behind that window is darker. Core Animation shapes draw both,
/// without a bitmap.
///
/// Nothing runs while the window rests. When the owner reports a possible
/// move, the controller compares its frame with what WindowServer shows for
/// that one window, up to 60 times a second, until it rests again.
@MainActor
public final class FocusFrameController: GlideFocusEffects {
    /// A display in AppKit's coordinates.
    struct Screen: Equatable {
        var id: CGDirectDisplayID
        var frame: CGRect
        /// The display without the menu bar and the Dock.
        var usable: CGRect
        var scale: CGFloat
    }

    static let fadeTime = 0.15
    /// A dragged window leaves its border behind, so the border goes quickly.
    static let pauseTime = 0.05
    /// Above ordinary windows, below floating ones.
    static let raisedLevel = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1)
    /// Reading stops when the window did not change for this long.
    static let quietTime = 0.4
    /// How long brief dimming stays, and how long it then takes to go.
    static let briefTime = 1.2
    static let briefFade = 0.4

    public var effects = FocusEffects() {
        didSet { if effects != oldValue { rebuild(from: oldValue) } }
    }
    /// Whether the panels appear in screenshots and screen recordings.
    public var showsInScreenRecordings = false {
        didSet {
            for panel in dims.values + [border?.panel].compactMap({ $0 }) {
                panel.sharingType = OverlayCapturePolicy.sharingType(showsInRecordings: showsInScreenRecordings)
            }
        }
    }

    var screens: @MainActor () -> [Screen] = { Screen.current() }
    var mainScreenFrame: @MainActor () -> CGRect? = { NSScreen.screens.first?.frame }
    var makePanel: @MainActor () -> NSPanel = { FocusFrameController.makeDefaultPanel() }
    var order: @MainActor (NSPanel, NSWindow.OrderingMode, Int) -> Void = { $0.order($1, relativeTo: $2) }
    var isOnCurrentDesktop: @MainActor (NSPanel) -> Bool = { $0.isOnActiveSpace }
    var liveWindow: @MainActor (Int) -> FocusHaloController.LiveWindow? = { .init(number: $0) }
    var isAbove: @MainActor (Int, Int) -> Bool = { FocusFrameController.isWindow($0, above: $1) }
    var time: @MainActor () -> CFTimeInterval = { CACurrentMediaTime() }
    /// False in tests, which call `followWindow()` themselves.
    var usesDisplayLink = true

    public private(set) var target: FocusHaloTarget?
    private struct Border {
        var panel: NSPanel
        var layer: CALayer
        var look: FocusBorderLook
        var size: BTSize?
        var inset: Double?
        var radius: Double?
    }
    private var border: Border?
    private(set) var dims: [CGDirectDisplayID: NSPanel] = [:]
    /// The border waits for the end of a drag, or a Glide's picture carries it.
    private(set) var isPaused = false
    /// The Glide's picture has no border, because a drag had hidden it.
    private var returnsAfterPicture = false
    private(set) var isLent = false
    public var pictureFocusMoved: (@MainActor (WindowID?) -> Void)?
    public var pictureOrderChanged: (@MainActor () -> Bool)?
    public var dimmingOpened: (@MainActor () -> Void)?
    public private(set) var dimmingFade = SpringMotionOverlay.liftTime
    /// The focused window can still come above a Glide's picture. An app
    /// raises its window a moment after it reports the focus.
    private var checksOrder = false
    /// The border is above every ordinary window for the time of a click.
    private(set) var isRaised = false
    /// The panel of a Glide's picture that covers the focused window.
    private var cover: (number: Int, flying: Set<WindowID>)?
    private(set) var isFollowing = false
    private var link: CADisplayLink?
    private var changed: CFTimeInterval = 0
    /// The displays of the last arrangement. They change only with a new target
    /// or display.
    private var current: [Screen] = []
    private struct Arrangement: Equatable {
        var home: CGDirectDisplayID?
        var isFull = false
    }
    private var arrangement = Arrangement()
    /// Brief dimming is on until this ends.
    private(set) var brief: Task<Void, Never>?
    /// Brief dimming fades out until this closes its panels.
    private var leaving: [CGDirectDisplayID: (panel: NSPanel, ends: CFTimeInterval)] = [:]
    private let clock: BetterTileClock
    private var dimsNow: Bool { effects.dims && (!effects.dimsBriefly || brief != nil) }

    var borderPanel: NSPanel? { border?.panel }
    var borderLayer: CALayer? { border?.layer }

    public init(clock: BetterTileClock = .live) { self.clock = clock }

    // MARK: Owner

    /// Marks `target` as the focused window. A repeat repairs the order of the
    /// panels and the border's place.
    /// - Returns: False when the window is not on screen, such as a window on
    ///   another desktop. Then nothing changes.
    @discardableResult
    public func show(_ target: FocusHaloTarget) -> Bool {
        guard effects.isSteady, target.windowNumber > 0, mainScreenFrame() != nil,
              let live = liveWindow(target.windowNumber), live.isOnScreen, !live.frame.isEmpty else { return false }
        var shown = target
        shown.frame = live.frame
        let isNew = self.target?.windowNumber != target.windowNumber
        if isNew {
            isLent = false
            pictureFocusMoved?(target.windowID)
            isPaused = false
            isRaised = false
        }
        self.target = shown
        // Dimming that opens below can already be above a picture.
        checksOrder = true
        current = screens()
        // A panel stays on the desktop where it opened.
        if let panel = border?.panel, !isOnCurrentDesktop(panel), !isLent { closeBorder() }
        for (id, panel) in dims where !isOnCurrentDesktop(panel) { closeDim(id) }
        arrange()
        checkOrder()
        follow()
        return true
    }

    /// Darkens everything behind the focused window for a moment. A repeat
    /// starts the time again. It does nothing when the dimming stays.
    public func dimBriefly() {
        // The time also ends when the choice changes to steady dimming.
        brief?.cancel()
        brief = nil
        guard effects.dims, effects.dimsBriefly else { return }
        brief = Task { @MainActor [weak self, clock] in
            try? await clock.sleep(for: .seconds(Self.briefTime))
            guard !Task.isCancelled, let self else { return }
            self.brief = nil
            self.fadeDims()
        }
        guard let target else { return }
        arrangeDims(target, home: screen(for: target.frame))
        checksOrder = true
        follow()
    }

    private func fadeDims() {
        let panels = dims, follows = isFollowing, ends = time() + Self.briefFade
        guard !panels.isEmpty else { return }
        dims = [:]
        for (id, panel) in panels { leaving[id] = (panel, ends) }
        for panel in panels.values { fade(panel.contentView?.layer?.sublayers?.first, to: 0, for: Self.briefFade) }
        // The display link can belong to one of these panels.
        stopFollowing()
        if follows { follow() }
        dimmingFade = Self.briefFade
        _ = pictureOrderChanged?()
        dimmingFade = SpringMotionOverlay.liftTime
        Task { @MainActor [weak self, clock] in
            try? await clock.sleep(for: .seconds(Self.briefFade) + .milliseconds(20))
            for (id, panel) in panels { self?.endFade(of: panel, on: id, at: ends) ?? Self.close(panel) }
        }
    }

    /// A new action can have taken the panel back, and a later fade can have it now.
    private func endFade(of panel: NSPanel, on id: CGDirectDisplayID, at ends: CFTimeInterval) {
        guard dims[id] !== panel else { return }
        if let now = leaving[id], now.panel === panel {
            guard now.ends == ends else { return }
            leaving[id] = nil
        }
        Self.close(panel)
    }

    public var isTargetOnScreen: Bool {
        target.flatMap { liveWindow($0.windowNumber) }?.isOnScreen == true
    }

    /// A click can raise the window above its own border, and macOS reports no
    /// event for that. Keep the border in sight until `restack()`.
    public func raiseBorder() {
        guard let border, !isPaused, !isLent else { return }
        isRaised = true
        border.panel.level = Self.raisedLevel
    }

    /// Puts the panels back around the window, in the ordinary window order.
    public func restack() {
        isRaised = false
        guard let target else { return }
        if let border { orderBorder(border.panel, above: target.windowNumber) }
        for panel in dims.values { order(panel, .below, target.windowNumber) }
        // A click also raises a window that flies in the picture.
        checksOrder = true
        checkOrder()
        if checksOrder { follow() }
    }

    /// Lets the border and the picture's dimming follow the real window order
    /// after a window came above the picture.
    private func checkOrder() {
        guard checksOrder, let target else { return }
        if let number = cover?.number, isAbove(target.windowNumber, number) {
            cover = nil
            if let panel = border?.panel { orderBorder(panel, above: target.windowNumber) }
        }
        let isSettled = pictureOrderChanged?() ?? true
        checksOrder = cover != nil || !isSettled
    }

    private func orderBorder(_ panel: NSPanel, above number: Int) {
        guard !isRaised else { return }
        if panel.level != .normal { panel.level = .normal }
        let covers = cover.map { cover in target.map { !cover.flying.contains($0.windowID) } ?? false } ?? false
        order(panel, .above, covers ? cover?.number ?? number : number)
    }

    /// Removes both effects and frees their panels.
    public func hide() {
        if target != nil { pictureFocusMoved?(nil) }
        target = nil
        isPaused = false
        isLent = false
        isRaised = false
        // Brief dimming goes the way it would have gone a moment later.
        let fades = brief != nil
        brief?.cancel()
        brief = nil
        stopFollowing()
        closeBorder()
        if fades { fadeDims() }
        for id in Array(dims.keys) { closeDim(id) }
        _ = pictureOrderChanged?()
        checksOrder = false
        current = []
    }

    /// The focused window can be moving. Keep the border on it.
    public func follow() {
        guard target != nil else { return }
        changed = time()
        isFollowing = true
        // Without a panel there is no display link. A window that filled its
        // display can have its old size again.
        if border == nil, dims.isEmpty, refreshFrame() == true, target.map(arrangement(of:)) != arrangement { arrange() }
        guard usesDisplayLink, link == nil, let view = (border?.panel ?? dims.values.first)?.contentView else { return }
        let link = view.displayLink(target: FocusFrameFollower(controller: self), selector: #selector(FocusFrameFollower.fire))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// The user started to drag or resize a window. The pointer marks the
    /// window during that time, and a border would trail behind it.
    public func pauseBorder() {
        guard target != nil, border != nil, !isPaused else { return }
        isPaused = true
        fade(border?.layer, to: 0, for: Self.pauseTime)
    }

    public func resumeBorder() {
        guard isPaused else { return }
        isPaused = false
        guard let live = refreshFrame() else { return hide() }
        guard live else { return }
        place()
        if !isLent { fade(border?.layer, to: 1, for: Self.fadeTime) }
    }

    // MARK: Glide

    public var focusedWindowID: WindowID? { target?.windowID }
    public var focusedOutline: (frame: BTRect, radius: Double)? { target.map { ($0.frame, $0.cornerRadius) } }
    public var frontNumbers: Set<CGWindowID> {
        let front = border?.panel.windowNumber ?? (dims.isEmpty && leaving.isEmpty ? nil : target?.windowNumber)
        // Without a focused window, only the panels themselves show the place.
        let numbers = [front].compactMap { $0 } + leaving.values.map(\.panel.windowNumber)
        return Set(numbers.compactMap { CGWindowID(exactly: $0) }.filter { $0 > 0 })
    }

    public func border(for id: WindowID) -> FocusBorderLook? {
        guard target?.windowID == id, !isPaused else { return nil }
        return border?.look
    }

    public func borderInset(at frame: BTRect) -> Double {
        guard let look = border?.look else { return 0 }
        return FocusBorderGeometry.inset(window: frame, width: look.line, usable: usable(for: frame))
    }

    public func dimming(on display: CGDirectDisplayID) -> Double {
        dims[display] == nil ? 0 : effects.dimming.opacity
    }

    public func leavingDimming(on display: CGDirectDisplayID) -> (strength: Double, seconds: Double)? {
        guard dims[display] == nil, let (panel, ends) = leaving[display] else { return nil }
        let seconds = ends - time()
        guard seconds > 0, let shade = panel.contentView?.layer?.sublayers?.first else { return nil }
        // Not drawn yet: the fade has only just begun.
        return (Double(shade.presentation()?.opacity ?? Float(effects.dimming.opacity)), seconds)
    }

    public func dimmingLeft(_ picture: Int, on display: CGDirectDisplayID) -> Bool {
        dims[display].map { isAbove($0.windowNumber, picture) } ?? true
    }

    public func glideBegan(with id: WindowID, at time: CFTimeInterval) {
        guard target?.windowID == id, let layer = border?.layer else { return }
        returnsAfterPicture = isPaused
        guard !isLent else { return }
        isLent = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAllAnimations()
        layer.opacity = 0
        let now = self.time()
        if time > now, !isPaused {
            // Stay until the picture can be seen. Core Animation then hides
            // the border on time, even while the main thread is busy.
            let hold = CABasicAnimation(keyPath: "opacity")
            hold.fromValue = 1
            hold.toValue = 1
            hold.beginTime = now
            hold.duration = time - now
            hold.fillMode = .backwards
            layer.add(hold, forKey: "opacity")
        }
        CATransaction.commit()
    }

    public func glideEnded() {
        guard isLent else { return }
        isLent = false
        guard let live = refreshFrame() else { return hide() }
        guard live else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place()
        border?.layer.removeAllAnimations()
        border?.layer.opacity = isPaused ? 0 : 1
        if returnsAfterPicture, !isPaused, let layer = border?.layer {
            // The picture is clear where the window was dropped. The border
            // would show there first, so wait until the picture is gone.
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.beginTime = time() + SpringMotionOverlay.liftTime
            fade.duration = Self.fadeTime
            fade.fillMode = .backwards
            layer.add(fade, forKey: "opacity")
        }
        CATransaction.commit()
        follow()
    }

    public func keepBorder(above number: Int, unlessOn flying: Set<WindowID>) {
        guard number > 0, let target, !isLent else { return }
        cover = (number, flying)
        if let panel = border?.panel { orderBorder(panel, above: target.windowNumber) }
    }

    public func pictureClosed(_ number: Int) {
        guard cover?.number == number else { return }
        cover = nil
        if let target, let panel = border?.panel { orderBorder(panel, above: target.windowNumber) }
    }

    // MARK: Following

    /// Compares the border with the window on screen.
    func followWindow() {
        let before = target?.frame
        guard let live = refreshFrame() else { return hide() }
        guard live else { return stopFollowing() }
        checkOrder()
        if target?.frame != before {
            changed = time()
            // While a picture carries the border, the hidden panel already
            // goes to the real window, so it can replace the picture at once.
            if !isPaused, !(isLent && border?.layer.animation(forKey: "opacity") != nil) { place() }
            // Another display needs its own dimming, and a window that fills
            // its display needs none.
            if target.map(arrangement(of:)) != arrangement {
                arrange()
                // The display link can belong to a panel that just closed.
                follow()
            }
        } else if time() - changed > Self.quietTime, !isLent {
            stopFollowing()
        }
    }

    /// - Returns: Nil when the window is gone, false when it is not on screen.
    private func refreshFrame() -> Bool? {
        guard var target, let live = liveWindow(target.windowNumber) else { return nil }
        guard live.isOnScreen, !live.frame.isEmpty else { return false }
        target.frame = live.frame
        self.target = target
        return true
    }

    private func stopFollowing() {
        isFollowing = false
        link?.invalidate()
        link = nil
    }

    // MARK: Drawing

    private func rebuild(from old: FocusEffects) {
        guard let target else { return }
        guard effects.isSteady else { return hide() }
        // Show the choice once.
        if old.dims != effects.dims || old.dimming != effects.dimming || old.dimsBriefly != effects.dimsBriefly { dimBriefly() }
        if border?.look != FocusBorderLook(effects) { closeBorder() }
        for panel in dims.values { (panel.contentView?.layer?.sublayers?.first)?.opacity = Float(effects.dimming.opacity) }
        show(target)
    }

    private func arrange() {
        guard let target else { return }
        arrangement = arrangement(of: target)
        arrangeBorder(target, shows: !arrangement.isFull)
        arrangeDims(target, home: screen(for: target.frame))
    }

    private func arrangement(of target: FocusHaloTarget) -> Arrangement {
        let home = screen(for: target.frame)
        // A window over the menu bar is full screen. On a display without a
        // menu bar, an ordinary maximized window has the same size.
        let isFull = home.map { $0.usable != $0.frame && FocusBorderGeometry.fills(target.frame, display: topLeft($0.frame)) } ?? false
        return Arrangement(home: home?.id, isFull: isFull)
    }

    private func arrangeBorder(_ target: FocusHaloTarget, shows: Bool) {
        guard shows, let look = FocusBorderLook(effects) else { return closeBorder() }
        // Accent and appearance changes give the same choice another color.
        if border?.look != look { closeBorder() }
        let opens = border == nil
        if opens {
            let panel = open()
            let layer = FocusBorderDrawing.make(look, scale: screen(for: target.frame)?.scale ?? 2)
            panel.contentView?.layer?.addSublayer(layer)
            border = Border(panel: panel, layer: layer, look: look)
        }
        guard let border else { return }
        place()
        if !isLent, !isPaused {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            border.layer.opacity = 1
            CATransaction.commit()
            // Between two windows it moves at once. A fade would show the old
            // border at the new place first, because a panel moves sooner than
            // its layers change.
            if opens { fadeIn(border.layer) }
        }
        orderBorder(border.panel, above: target.windowNumber)
    }

    private func place() {
        guard let target, let border, let mainFrame = mainScreenFrame() else { return }
        let inset = borderInset(at: target.frame), padding = border.look.padding
        let rect = CoordinateConverter.toAppKit(target.frame.insetBy(dx: -padding, dy: -padding), mainScreenFrame: mainFrame)
        let moves = border.panel.frame != rect
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer {
            CATransaction.commit()
            // The panel is already at its new place. Send the new shape now,
            // not at the end of this event.
            if moves { CATransaction.flush() }
        }
        if moves { border.panel.setFrame(rect, display: false) }
        guard border.size != target.frame.size || border.inset != inset || border.radius != target.cornerRadius else { return }
        FocusBorderDrawing.position(
            border.layer, look: border.look,
            on: CGRect(x: padding, y: padding, width: target.frame.size.width, height: target.frame.size.height),
            radius: target.cornerRadius, inset: inset
        )
        self.border?.size = target.frame.size
        self.border?.inset = inset
        self.border?.radius = target.cornerRadius
    }

    private func arrangeDims(_ target: FocusHaloTarget, home: Screen?) {
        // Nothing is behind a window that fills its display.
        let wanted = !dimsNow ? [] : current.filter {
            $0.id == home?.id ? !arrangement.isFull : effects.dimsOtherDisplays
        }
        for id in dims.keys where !wanted.contains(where: { $0.id == id }) { closeDim(id) }
        let before = Set(dims.keys)
        for screen in wanted {
            let panel = dims[screen.id] ?? takeBack(screen.id) ?? {
                let panel = open()
                let shade = CALayer()
                shade.backgroundColor = .black
                shade.opacity = Float(effects.dimming.opacity)
                panel.contentView?.layer?.addSublayer(shade)
                dims[screen.id] = panel
                fadeIn(shade)
                return panel
            }()
            if panel.frame != screen.frame { panel.setFrame(screen.frame, display: false) }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panel.contentView?.layer?.sublayers?.first?.frame = CGRect(origin: .zero, size: screen.frame.size)
            CATransaction.commit()
            order(panel, .below, target.windowNumber)
        }
        if !before.isSuperset(of: dims.keys) { dimmingOpened?() }
    }

    /// Dimming that fades out becomes strong again. A second panel over it
    /// would darken the screen twice.
    private func takeBack(_ id: CGDirectDisplayID) -> NSPanel? {
        guard let panel = leaving[id]?.panel, isOnCurrentDesktop(panel) else { return nil }
        leaving[id] = nil
        fade(panel.contentView?.layer?.sublayers?.first, to: Float(effects.dimming.opacity), for: Self.fadeTime, .easeOut)
        dims[id] = panel
        return panel
    }

    private func screen(for frame: BTRect) -> Screen? {
        guard let mainFrame = mainScreenFrame() else { return nil }
        let rect = CoordinateConverter.toAppKit(frame, mainScreenFrame: mainFrame)
        func overlap(_ screen: Screen) -> CGFloat {
            let shared = screen.frame.intersection(rect)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        return current.max { overlap($0) < overlap($1) }
    }

    private func usable(for frame: BTRect) -> BTRect? { screen(for: frame).map { topLeft($0.usable) } }

    private func topLeft(_ rect: CGRect) -> BTRect {
        CoordinateConverter.toTopLeft(rect, mainScreenFrame: mainScreenFrame() ?? .zero)
    }

    private func open() -> NSPanel {
        let panel = makePanel()
        panel.sharingType = OverlayCapturePolicy.sharingType(showsInRecordings: showsInScreenRecordings)
        let view = FocusPanelView()
        view.colorsChanged = { [weak self] in self?.colorsChanged() }
        view.wantsLayer = true
        view.layerContentsRedrawPolicy = .never
        panel.contentView = view
        return panel
    }

    private func colorsChanged() {
        guard let target, let look = border?.look, look != FocusBorderLook(effects) else { return }
        show(target)
    }

    private func closeBorder() {
        guard let panel = border?.panel else { return }
        border = nil
        close(panel)
    }

    private func closeDim(_ id: CGDirectDisplayID) {
        dims.removeValue(forKey: id).map(close)
    }

    private func close(_ panel: NSPanel) {
        // The display link belongs to a panel's view.
        stopFollowing()
        Self.close(panel)
    }

    private static func close(_ panel: NSPanel) {
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    private func fadeIn(_ layer: CALayer) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = Self.fadeTime
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "opacity")
    }

    private func fade(_ layer: CALayer?, to opacity: Float, for seconds: Double, _ timing: CAMediaTimingFunctionName = .linear) {
        guard let layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
        fade.duration = seconds
        fade.timingFunction = CAMediaTimingFunction(name: timing)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = opacity
        layer.add(fade, forKey: "opacity")
        CATransaction.commit()
    }

    /// Asks WindowServer for the order of two windows on screen. For a window
    /// that is not on screen, it would list every other window as above.
    static func isWindow(_ number: Int, above other: Int) -> Bool {
        guard number > 0, FocusHaloController.LiveWindow(number: other)?.isOnScreen == true,
              let other = CGWindowID(exactly: other) else { return false }
        let above = CGWindowListCopyWindowInfo(.optionOnScreenAboveWindow, other) as? [[CFString: Any]] ?? []
        return above.contains { $0[kCGWindowNumber] as? Int == number }
    }

    private static func makeDefaultPanel() -> NSPanel {
        let panel = OverlayPanel(defer: false)
        panel.level = .normal
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        return panel
    }
}

/// Reports a new accent color and a change between Light and Dark.
private final class FocusPanelView: NSView {
    var colorsChanged: @MainActor () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        NotificationCenter.default.addObserver(self, selector: #selector(report), name: NSColor.systemColorsDidChangeNotification, object: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        report()
    }

    // The change can close this view, so let its caller finish first.
    @objc private func report() { Task { [weak self] in self?.colorsChanged() } }
}

/// A display link keeps its target, so the target must not keep the controller.
@MainActor
private final class FocusFrameFollower: NSObject {
    private weak var controller: FocusFrameController?

    init(controller: FocusFrameController) { self.controller = controller }

    @objc func fire() { controller?.followWindow() }
}

extension FocusFrameController.Screen {
    @MainActor
    static func current() -> [Self] {
        NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map {
                Self(id: $0.uint32Value, frame: screen.frame, usable: screen.visibleFrame, scale: screen.backingScaleFactor)
            }
        }
    }
}
