// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI

/// The look shared by the window previews, the Window Switcher and the Tabbed surfaces.
public enum FloatingPanelStyle {
    public static let panelRadius: CGFloat = 22
    public static let cardRadius: CGFloat = 12
    public static let rowRadius = PopupGlass.innerRadius
    /// The tab strip's glass, outline and dragged tab, and the hole the curtain leaves for the strip.
    public static let stripRadius: CGFloat = 10
    public static let tabRadius: CGFloat = 7

    public static let restingFill = 0.06
    public static let hoverFill = 0.12
    public static let pressedFill = 0.21
    public static let hoverEdge = 0.18
    public static let selectedFill = 0.28
    public static let hoverDuration = 0.12

    /// A long document or page title must not stretch a menu.
    public static func menuTitle(_ title: String, limit: Int = 38) -> String {
        guard title.count > limit else { return title }
        let half = (limit - 1) / 2
        return title.prefix(half).trimmingCharacters(in: .whitespaces) + "…"
            + title.suffix(half).trimmingCharacters(in: .whitespaces)
    }
}

extension CGPath {
    /// The continuous corner that SwiftUI and a layer's `cornerCurve` draw.
    static func continuous(_ rect: CGRect, radius: CGFloat) -> CGPath {
        RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
    }
}

extension NSBezierPath {
    static func continuous(_ rect: NSRect, radius: CGFloat) -> NSBezierPath {
        NSBezierPath(cgPath: .continuous(rect, radius: radius))
    }
}

extension NSView {
    /// Crossfade this view's next drawing. Call it with the change that redraws the view.
    /// The view keeps one opaque or clear layer, so nothing else moves.
    func fadeNextDrawing() {
        guard window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = FloatingPanelStyle.hoverDuration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer?.add(fade, forKey: "BetterTileFade")
    }

    /// Fill and edge of a card, row or tab, as in the window previews.
    /// White fills cost white text its contrast on Dark glass, so a card that `carriesText` there
    /// has a fainter fill and a stronger edge.
    func drawCard(_ rect: NSRect, radius: CGFloat, hovered: Bool = false, pressed: Bool = false,
                  selected: Bool = false, active: Bool = true, solid: Bool = false, line: CGFloat = 2,
                  carriesText: Bool = false) {
        let ink = NSColor.labelColor
        let shape = NSBezierPath.continuous(rect, radius: radius)
        if selected && active {
            (solid ? PopupGlass.accentShadeColor
                : NSColor.controlAccentColor.withAlphaComponent(FloatingPanelStyle.selectedFill)).setFill()
            shape.fill()
            guard !solid else { return }
            NSColor.controlAccentColor.setStroke()
        } else {
            let faint = carriesText && !solid && effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let fill = faint ? (pressed ? 0.10 : selected || hovered ? 0.05 : 0.02)
                : selected || pressed ? FloatingPanelStyle.pressedFill
                : hovered ? FloatingPanelStyle.hoverFill : FloatingPanelStyle.restingFill
            ink.withAlphaComponent(fill).setFill()
            shape.fill()
            guard selected || hovered || pressed || solid else { return }
            ink.withAlphaComponent(solid ? 0.32 : faint ? (selected ? 0.8 : 0.35) : FloatingPanelStyle.hoverEdge).setStroke()
        }
        // The line stays inside the shape, like SwiftUI's `strokeBorder`.
        let width = selected && active ? line : solid || (carriesText && selected) ? 1 : 0.5
        let edge = NSBezierPath.continuous(rect.insetBy(dx: width / 2, dy: width / 2), radius: max(0, radius - width / 2))
        edge.lineWidth = width
        edge.stroke()
    }
}

/// Animate only presentation. Selection, hit testing and dismissal are immediate.
/// Previews, the switcher and the Tabbed popups all open and close with these values.
@MainActor public enum WorkspacePanelMotion {
    static let revealKey = "BetterTileWorkspaceReveal"
    static let scaleKey = "BetterTileWorkspaceScale"
    static let exitKey = "BetterTileWorkspaceExit"
    public static let exitDuration = 0.14

    /// What a moving panel shows at one moment. A turn starts here, so nothing jumps.
    struct Pose {
        var transform = CATransform3DIdentity
        var contentOpacity: Float = 1
        var windowAlpha: CGFloat = 1

        init(transform: CATransform3D = CATransform3DIdentity, contentOpacity: Float = 1, windowAlpha: CGFloat = 1) {
            self.transform = transform
            self.contentOpacity = contentOpacity
            self.windowAlpha = windowAlpha
        }

        @MainActor init(of panel: NSPanel) {
            let shown = panel.contentView?.layer?.presentation()
            transform = shown?.transform ?? CATransform3DIdentity
            contentOpacity = shown?.opacity ?? 1
            windowAlpha = panel.alphaValue
        }
    }

    /// `button` is the screen position of the button that opened a popup.
    public static func reveal(_ panel: NSPanel, edge: DockCompanionPlacement.Edge? = nil, button: NSPoint? = nil) {
        reveal(panel, edge: edge, button: button, from: nil)
    }

    static func reveal(_ panel: NSPanel, edge: DockCompanionPlacement.Edge? = nil, button: NSPoint?, from pose: Pose?) {
        guard panel.isVisible, let screen = panel.screen, let layer = panel.contentView?.layer else { return }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // Dock panels and popups keep a short fade with Reduce Motion. The
        // switcher answers a key press and appears at once.
        let hasOrigin = edge != nil || button != nil
        guard !reduced || hasOrigin else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = pose?.contentOpacity ?? (reduced ? 0 : 0.58)
        fade.toValue = 1
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        // The switcher answers a key. A popup keeps the previews' timing.
        fade.duration = panel.canBecomeKey && button == nil ? 0.11 : 0.12
        fade.preferredFrameRateRange = range(maximum: screen.maximumFramesPerSecond)
        layer.add(fade, forKey: revealKey)
        if let pose, pose.windowAlpha < 1 {
            panel.alphaValue = pose.windowAlpha
            NSAnimationContext.runAnimationGroup { context in
                context.duration = fade.duration
                context.timingFunction = fade.timingFunction
                panel.animator().alphaValue = 1
            }
        }
        guard !reduced else { return }
        // Grow from the edge closest to the Dock, or from the button. Animate
        // the presentation layer only so a fast click still lands on the final target.
        let entry = CABasicAnimation(keyPath: "transform")
        entry.fromValue = pose?.transform ?? origin(panel, layer: layer, edge: edge, button: button)
        entry.toValue = CATransform3DIdentity
        entry.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.84, 0.32, 1.0)
        entry.duration = hasOrigin ? 0.165 : 0.115
        entry.preferredFrameRateRange = fade.preferredFrameRateRange
        layer.add(entry, forKey: scaleKey)
    }

    /// The entrance in reverse. A window with a shadow fades as a whole. A panel without one
    /// fades its content: AppKit steps a window's alpha on the main thread, and after an idle
    /// time or a busy moment the first step can jump to the end.
    /// The panel is already out of use while this plays.
    public static func retire(_ panel: NSPanel, edge: DockCompanionPlacement.Edge?, button: NSPoint? = nil,
                              finished: @escaping @MainActor () -> Void) {
        let layer = panel.contentView?.layer
        let fadesContent = layer != nil && !panel.hasShadow
        CATransaction.begin()
        if fadesContent { CATransaction.setCompletionBlock { MainActor.assumeIsolated { finished() } } }
        if let layer {
            let pose = Pose(of: panel)
            // A panel that is still appearing leaves from what it shows now.
            // Its own fade would otherwise brighten it while it leaves.
            if fadesContent || pose.contentOpacity < 1 {
                leave(from: pose.contentOpacity, to: fadesContent ? 0 : pose.contentOpacity, keyPath: "opacity", key: revealKey, on: layer, of: panel)
            }
            if edge != nil || button != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                layer.removeAnimation(forKey: scaleKey)
                leave(from: pose.transform, to: origin(panel, layer: layer, edge: edge, button: button),
                      keyPath: "transform", key: exitKey, on: layer, of: panel)
            }
        }
        CATransaction.commit()
        // The time of the exit starts when it is sent. Send it now, or the panel stands still
        // until the caller's next work is done.
        CATransaction.flush()
        guard !fadesContent else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = exitDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { finished() }
        }
    }

    static func leave(from: Any, to: Any, keyPath: String, key: String, on layer: CALayer, of panel: NSPanel) {
        let exit = CABasicAnimation(keyPath: keyPath)
        exit.fromValue = from
        exit.toValue = to
        exit.timingFunction = CAMediaTimingFunction(name: .easeIn)
        exit.duration = exitDuration
        exit.fillMode = .forwards
        exit.isRemovedOnCompletion = false
        exit.preferredFrameRateRange = range(maximum: panel.screen?.maximumFramesPerSecond ?? 60)
        layer.add(exit, forKey: key)
    }

    private static func origin(_ panel: NSPanel, layer: CALayer, edge: DockCompanionPlacement.Edge?,
                               button: NSPoint?) -> CATransform3D {
        guard let button else { return entryTransform(bounds: layer.bounds, edge: edge) }
        return entryTransform(bounds: layer.bounds,
                              button: CGPoint(x: button.x - panel.frame.minX, y: button.y - panel.frame.minY))
    }

    /// A layer's transform works in the coordinates of the layer above it. For a panel's
    /// content view these start at the bottom, also when the view itself is flipped.
    public static func entryTransform(bounds: CGRect, edge: DockCompanionPlacement.Edge?) -> CATransform3D {
        var anchor = CGPoint(x: bounds.midX, y: bounds.midY)
        var sx = 0.982, sy = 0.982
        switch edge {
        case .bottom:
            anchor.y = bounds.minY
            sx = 0.978
            sy = 0.86
        case .left, .right:
            anchor.x = edge == .left ? bounds.minX : bounds.maxX
            sx = 0.86
            sy = 0.978
        case nil: break
        }
        return scale(sx, sy, about: anchor)
    }

    /// A popup hangs below or above its button, so it grows like a preview on
    /// a bottom Dock. The point nearest the button stays fixed. `button` is in
    /// window coordinates.
    static func entryTransform(bounds: CGRect, button: CGPoint) -> CATransform3D {
        scale(0.978, 0.86, about: CGPoint(x: min(max(bounds.minX + button.x, bounds.minX), bounds.maxX),
                                          y: min(max(bounds.minY + button.y, bounds.minY), bounds.maxY)))
    }

    private static func scale(_ sx: CGFloat, _ sy: CGFloat, about anchor: CGPoint) -> CATransform3D {
        let translation = CATransform3DMakeTranslation(anchor.x * (1 - sx), anchor.y * (1 - sy), 0)
        return CATransform3DScale(translation, sx, sy, 1)
    }

    public static func range(maximum: Int) -> CAFrameRateRange {
        let rate = Float(maximum > 0 ? min(maximum, 120) : 60)
        return .init(minimum: min(60, rate), maximum: rate, preferred: rate)
    }
}
