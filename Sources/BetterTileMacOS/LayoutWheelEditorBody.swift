// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import IOSurface
import Metal
import BetterTileCore
import Observation

/// Where the product renderer puts the wheel's rings at rest, in points from the centre.
/// The Settings editor scales these to its own canvas so its overlays sit on the drawn rings.
public struct LayoutWheelEditorBodyGeometry: Equatable, Sendable {
    public var outerRadius: Double
    public var wellRadius: Double
    /// The edge between the inner and the outer ring, or nil for one ring.
    public var stepRadius: Double?
    /// Inner ring first.
    public var iconRadii: [Double]
    public var dropletRadius: Double

    public init(style: LayoutWheelStyle, levelCount: LayoutWheelLevelCount) {
        let layout = LayoutWheelLiquidContent(configuration: .init(style: style, levelCount: levelCount),
                                              levelCount: levelCount).layout
        outerRadius = layout.outerRadius
        wellRadius = layout.wellRadius
        stepRadius = layout.stepRadius
        iconRadii = layout.iconRadii
        dropletRadius = layout.dropletRadius
    }
}

/// One still of the wheel body for the Settings editor, with one fan droplet for Grouped.
///
/// Each still is an IOSurface the renderer drew into directly. The editor shows it as layer contents, so
/// the pixels exist once: no readback, no bitmap copy, and no decoded copy in Core Animation.
public struct LayoutWheelEditorBodyPicture {
    /// The whole drawing square, shadow included. Its centre is the wheel centre.
    public let body: IOSurface
    /// The side of `body`, in renderer points.
    public let diameter: Double
    /// The droplet square, `dropletRadius + 1` points from its centre to each edge. Show it clipped
    /// to a circle so no shadow corner shows.
    public let droplet: IOSurface?

    public init(body: IOSurface, diameter: Double, droplet: IOSurface?) {
        self.body = body
        self.diameter = diameter
        self.droplet = droplet
    }
}

/// The editor's wheel body, drawn once by the product renderer and cached.
///
/// The still is neutral (no selection highlight) and label-free (no icons, no centre name), and it
/// carries no material stand-in: the Settings page composites it over its own masked blur. One
/// picture is kept, for the current key. It is rebuilt only when the key changes and freed when the
/// page disappears or its window closes, like `LayoutWheelStyleSnapshots`.
@Observable @MainActor public final class LayoutWheelEditorBody: NSObject {
    /// What the drawn pixels depend on. Group contents, icons and the selection are overlays, so
    /// they never cause a render. Size scales the whole drawing uniformly, so the editor draws
    /// Medium.
    public struct Key: Hashable, Sendable {
        public var style: LayoutWheelStyle
        public var levelCount: LayoutWheelLevelCount
        public var dark: Bool
        public var opaque: Bool
        public var translucency: Double
        /// The blur under the picture, which the editor draws itself.
        public var blurTranslucency: Double
        public var highlight: LayoutWheelLiquidSettings.HighlightColour
        /// Device pixels for each renderer point of the body.
        public var pixelsPerPoint: Double
        /// Device pixels for each renderer point of a fan droplet.
        public var dropletPixelsPerPoint: Double

        /// - Parameters:
        ///   - appearance: Glass transparency, which the overlay applies on top of the wheel's own value.
        ///   - pixelsPerPoint: Device pixels per renderer point at which the editor shows the body.
        ///   - dropletPixelsPerPoint: The same for a fan droplet, which the editor draws larger.
        public init(configuration: LayoutWheelConfiguration, dark: Bool, opaque: Bool,
                    appearance: OverlayAppearance = .init(), pixelsPerPoint: Double,
                    dropletPixelsPerPoint: Double? = nil) {
            let liquid = configuration.appearance.liquid
            style = configuration.style
            levelCount = configuration.levelCount
            self.dark = dark
            self.opaque = opaque
            // The opaque body ignores translucency, so it never renders again for it.
            translucency = opaque ? 0 : LayoutWheelLiquidDefaults.translucency(liquid, dark: dark, appearance: appearance)
            blurTranslucency = opaque ? 0 : LayoutWheelLiquidDefaults.blurTranslucency(liquid, dark: dark, appearance: appearance)
            highlight = liquid.look.highlightColour
            // Quarter steps: a window moved between displays renders once, never per point of scale.
            self.pixelsPerPoint = Self.step(pixelsPerPoint)
            self.dropletPixelsPerPoint = configuration.style == .grouped ? Self.step(dropletPixelsPerPoint ?? pixelsPerPoint) : 0
        }

        private static func step(_ value: Double) -> Double { min(8, max(1, (value * 4).rounded(.up) / 4)) }

        /// True when only the tint differs: the same shape at the same size, so the old picture can
        /// stand in while a new tint waits to render.
        public func hasSameShape(as other: Self) -> Bool {
            style == other.style && levelCount == other.levelCount && dark == other.dark && opaque == other.opaque
                && pixelsPerPoint == other.pixelsPerPoint && dropletPixelsPerPoint == other.dropletPixelsPerPoint
        }
    }

    @ObservationIgnored private var key: Key?
    @ObservationIgnored private var stored: LayoutWheelEditorBodyPicture?
    @ObservationIgnored var render: (Key) -> LayoutWheelEditorBodyPicture?
    @ObservationIgnored private weak var window: NSWindow?
    public private(set) var isActive = true
    public private(set) var revision = 0
    /// Completed renders, for tests and diagnostics.
    public private(set) var renderCount = 0

    public override convenience init() { self.init(render: Self.renderPicture) }

    init(render: @escaping (Key) -> LayoutWheelEditorBodyPicture?) {
        self.render = render
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosed(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Ties the cache to the page's window. Leaving every window frees the picture.
    public func observe(window: NSWindow?) {
        self.window = window
        isActive = window != nil
        if window == nil { removeAll() }
    }

    @objc private func windowClosed(_ note: Notification) {
        guard note.object as? NSWindow === window else { return }
        isActive = false
        removeAll()
    }

    @objc private func windowBecameKey(_ note: Notification) {
        if note.object as? NSWindow === window { isActive = true }
    }

    /// Cached pixels only. A body pass never renders. A picture of the same shape stands in while a new
    /// tint waits to render, so a translucency drag never shows an empty wheel.
    public func picture(for key: Key) -> LayoutWheelEditorBodyPicture? {
        _ = revision
        guard isActive, let stored = self.key, stored == key || stored.hasSameShape(as: key) else { return nil }
        return self.stored
    }

    /// True when `key` needs a render and the shown picture only differs in tint, so the caller may wait
    /// for the tint to settle first.
    public func canDefer(_ key: Key) -> Bool {
        guard let stored = self.key, self.stored != nil else { return false }
        return stored != key && stored.hasSameShape(as: key)
    }

    /// Renders `key` unless it is already cached. The previous picture is dropped first, so at most
    /// one body and one droplet are alive. Synchronous: a caller's task never holds the cache across a
    /// suspension, so a closed page frees it at once.
    public func load(_ key: Key) {
        guard isActive, self.key != key || stored == nil else { return }
        stored = nil
        self.key = key
        let picture = autoreleasepool { render(key) }
        stored = picture
        if picture != nil { renderCount += 1 }
        revision += 1
    }

    public func removeAll() {
        key = nil
        stored = nil
        revision += 1
    }

    public var hasPicture: Bool { stored != nil }

    /// The blur's opacity over the editor backdrop, as the overlay sets it for `translucency`.
    public static func blurOpacity(translucency: Double) -> Double {
        LayoutWheelLiquidStyle.blurOpacity(translucency: translucency)
    }

    // MARK: Rendering

    private static func configuration(for key: Key, style: LayoutWheelStyle, levelCount: LayoutWheelLevelCount) -> LayoutWheelConfiguration {
        var configuration = LayoutWheelConfiguration(style: style, levelCount: levelCount)
        configuration.appearance.size = .medium
        configuration.appearance.liquid = .init(appearance: key.dark ? .dark : .light)
        configuration.appearance.liquid.look.highlightColour = key.highlight
        // A still at rest never stretches toward a pointer, so it needs no room for it.
        configuration.appearance.liquid.feel.stretch = 0
        configuration.appearance.liquid.motion.pointerLean = false
        return configuration
    }

    /// The body alone: no fan room (fans are drawn separately), so the square is the rim and its shadow.
    static func bodyConfiguration(for key: Key) -> LayoutWheelConfiguration {
        var configuration = configuration(for: key, style: key.style, levelCount: key.levelCount)
        if key.style == .grouped {
            for sector in LayoutWheelSector.allCases { configuration.setGroup(.init(quickAction: nil, options: []), at: sector) }
        }
        return configuration
    }

    private static func renderPicture(_ key: Key) -> LayoutWheelEditorBodyPicture? {
        let configuration = bodyConfiguration(for: key)
        let content = LayoutWheelLiquidDefaults.content(configuration: configuration, currentMode: .manual)
        guard let body = renderSurface(configuration: configuration, dark: key.dark, state: .init(), opaque: key.opaque,
                                       translucency: key.translucency, pixelsPerPoint: key.pixelsPerPoint) else { return nil }
        let droplet = key.style == .grouped ? renderDroplet(key) : nil
        return .init(body: body, diameter: content.diameter, droplet: droplet)
    }

    /// The renderer draws fan options only as part of a whole wheel. This draws Grouped · One Level with
    /// one group open and one option, through a viewport that covers only that droplet's square. Its
    /// option rests past the detach gap, so the square holds no neck.
    private static func renderDroplet(_ key: Key) -> IOSurface? {
        var configuration = configuration(for: key, style: .grouped, levelCount: .one)
        let sector = LayoutWheelSector.allCases.first { configuration.group(at: $0).options.count == 1 } ?? .right
        for other in LayoutWheelSector.allCases where other != sector {
            configuration.setGroup(.init(quickAction: nil, options: []), at: other)
        }
        let content = LayoutWheelLiquidDefaults.content(configuration: configuration, currentMode: .manual)
        let count = configuration.group(at: sector).options.count
        guard let position = content.submenuLayout?.positions(sector: sector, count: count).first else { return nil }
        let radius = content.layout.dropletRadius + 1
        let viewport = CGRect(x: content.diameter / 2 + position.x - radius, y: content.diameter / 2 + position.y - radius,
                              width: 2 * radius, height: 2 * radius)
        return renderSurface(configuration: configuration, dark: key.dark, state: .init(openSector: sector),
                             opaque: key.opaque, translucency: key.translucency,
                             pixelsPerPoint: key.dropletPixelsPerPoint, viewport: viewport)
    }

    /// Draws a resting, icon-free, label-free wheel straight into a new IOSurface.
    ///
    /// - Parameter viewport: The part of the drawing square to draw, in points from its top-left corner.
    ///   Nil draws the whole square.
    static func renderSurface(configuration: LayoutWheelConfiguration, dark: Bool, state: LayoutWheelLiquidState,
                              opaque: Bool, translucency: Double, pixelsPerPoint: Double, viewport: CGRect? = nil) -> IOSurface? {
        guard let pipeline = LayoutWheelLiquidPipeline.prepare(), let encoder = LayoutWheelLiquidEncoder(pipeline: pipeline)
        else { return nil }
        let content = LayoutWheelLiquidDefaults.content(configuration: configuration, currentMode: .manual)
        let style = LayoutWheelLiquidDefaults.snapshotStyle(configuration: configuration, dark: dark, opaque: opaque,
                                                             translucency: translucency)
        var model = LayoutWheelLiquid(layout: content.layout,
            tuning: LayoutWheelLiquidDefaults.tuning(configuration: configuration), reduceMotion: true)
        model.open()
        model.update(content.liquidInput(state))
        for _ in 0..<120 { model.advance(1.0 / 60); if model.isAtRest { break } }
        let area = viewport ?? CGRect(x: 0, y: 0, width: content.diameter, height: content.diameter)
        let width = max(1, Int(ceil(area.width * pixelsPerPoint)))
        let height = max(1, Int(ceil(area.height * pixelsPerPoint)))
        guard let surface = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4,
                                                   .pixelFormat: kCVPixelFormatType_32BGRA]) else { return nil }
        // The shader writes sRGB values; say so, or Core Animation would treat them as display RGB.
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, CGColorSpace(name: CGColorSpace.sRGB)!.copyPropertyList()!)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: LayoutWheelLiquidPipeline.pixelFormat,
                                                                  width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = pipeline.device.hasUnifiedMemory ? .shared : .managed
        guard let texture = pipeline.device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0) else { return nil }
        let center = CGPoint(x: content.diameter / 2 - area.minX, y: content.diameter / 2 - area.minY)
        guard encoder.draw(model, style: style, frame: .init(center: center, pointsPerPixel: 1 / pixelsPerPoint),
                           drawable: OffscreenWheelDrawable(texture: texture)),
              let fence = pipeline.queue.makeCommandBuffer() else { return nil }
        // Settings draws these on the main thread. A stalled GPU gives no picture, never a hang.
        guard LayoutWheelLiquidPipeline.commitAndWait(fence) else { return nil }
        return surface
    }
}
