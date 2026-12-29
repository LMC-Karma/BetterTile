// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit

/// The larger row belongs to this desktop. The last row moves up for context.
/// Neither row makes a claim about whether an individual window was restored.
@MainActor
final class SetupApplicationStrip {
    typealias LoadIcon = @Sendable (String) async -> CGImage?

    /// Resolve only the visible icons, off the command's main-actor path. No
    /// folder scan or launch. An absent app keeps the generic icon.
    @concurrent static func installedIcon(_ identifier: String) async -> CGImage? {
        guard !Task.isCancelled, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier),
              url.isFileURL, !Task.isCancelled else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        var rect = CGRect(x: 0, y: 0, width: 112, height: 112)
        return icon.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    let layer = CALayer()
    private(set) var current = CALayer()
    private(set) var previous: CALayer?
    private(set) var identifiers: [String] = []
    private(set) var overflow = 0
    private let load: LoadIcon?
    private var loading: Task<Void, Never>?
    private var icons: [CALayer] = []
    private var active: String?
    private static let size: CGFloat = 58
    private static let pitch: CGFloat = 65

    init(load: LoadIcon?) {
        self.load = load
        layer.addSublayer(current)
    }

    /// Keep the active app visible even when a desktop has more than seven apps.
    static func visible(_ setup: SetupProgress) -> [String] {
        guard setup.applications.count > 7 else { return setup.applications }
        var result = Array(setup.applications.prefix(6))
        if let active = setup.activeApplication, !result.contains(active) { result[5] = active }
        return result
    }

    func update(_ setup: SetupProgress, newDesktop: Bool, animated: Bool) {
        let visible = Self.visible(setup)
        let extra = setup.applications.count - visible.count
        let redraw = newDesktop || visible != identifiers || overflow != extra
        if redraw {
            // Only keep the immediate predecessor. Repeated reads of the same
            // desktop and changes of the active app never create a history row.
            if newDesktop {
                previous?.removeFromSuperlayer()
                previous = nil
                if !identifiers.isEmpty {
                    previous = current
                    for icon in icons {
                        icon.borderWidth = 0
                        icon.shadowOpacity = 0
                        icon.opacity = 1
                        icon.transform = CATransform3DIdentity
                    }
                    current.transform = CATransform3DMakeScale(0.49, 0.49, 1)
                    current.position.y = 51
                    current.opacity = 0.56
                    if animated {
                        Self.move(current, from: CATransform3DIdentity, y: 0, opacity: 1)
                    }
                }
            }
            if current !== previous { current.removeFromSuperlayer() }
            current = CALayer()
            layer.addSublayer(current)
            identifiers = visible
            overflow = extra
            makeIcons()
            if animated, newDesktop || previous == nil && active == nil {
                Self.move(current, from: CATransform3DMakeScale(0.82, 0.82, 1), y: -18, opacity: 0)
            }
        }
        active = setup.activeApplication
        for (id, icon) in zip(identifiers, icons) {
            let selected = id == active
            let scale: CGFloat = selected ? 1.08 : 1
            let old = icon.transform
            icon.transform = CATransform3DMakeScale(scale, scale, 1)
            icon.borderWidth = selected ? 1.8 : 0
            icon.shadowColor = icon.borderColor
            icon.shadowOffset = .zero
            icon.shadowOpacity = selected ? 0.42 : 0
            icon.shadowRadius = 8
            icon.opacity = active == nil || selected ? 1 : 0.67
            if animated, !CATransform3DEqualToTransform(old, icon.transform) {
                Self.animate(icon, "transform", from: old, duration: 0.18)
            }
        }
        if !animated { stopAnimations() }
    }

    private func makeIcons() {
        loading?.cancel()
        let count = identifiers.count + (overflow > 0 ? 1 : 0)
        let start = -CGFloat(count - 1) * Self.pitch / 2
        let symbol = NSImage.SymbolConfiguration(pointSize: 36, weight: .regular)
            .applying(.init(paletteColors: [.white]))
        let fallback = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)?
            .withSymbolConfiguration(symbol)?
            .cgImage(forProposedRect: nil, context: nil, hints: nil)
        icons = identifiers.indices.map { index in
            let icon = CALayer()
            icon.bounds = CGRect(x: 0, y: 0, width: Self.size, height: Self.size)
            icon.position = CGPoint(x: start + CGFloat(index) * Self.pitch, y: 0)
            icon.contentsGravity = .resizeAspect
            icon.contents = fallback
            icon.cornerRadius = Self.size / 4
            icon.cornerCurve = .continuous
            icon.borderColor = NSColor(srgbRed: 0.44, green: 0.84, blue: 1, alpha: 1).cgColor
            current.addSublayer(icon)
            return icon
        }
        if overflow > 0 {
            let label = CATextLayer()
            label.string = "+\(overflow)"
            label.font = NSFont.systemFont(ofSize: 16, weight: .semibold)
            label.fontSize = overflow > 99 ? 13 : 16
            label.foregroundColor = NSColor.white.cgColor
            label.alignmentMode = .center
            label.contentsScale = 2
            label.bounds = CGRect(x: 0, y: 0, width: Self.size, height: 22)
            label.position = CGPoint(x: -start, y: 0)
            current.addSublayer(label)
        }
        guard let load, !identifiers.isEmpty else { return }
        loading = Task { @MainActor [weak self, identifiers] in
            for (index, id) in identifiers.enumerated() {
                guard !Task.isCancelled else { return }
                let image = await load(id)
                guard !Task.isCancelled, let self, self.identifiers == identifiers else { return }
                guard let image else { continue }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                icons[index].contents = image
                CATransaction.commit()
            }
        }
    }

    func finish(animated: Bool) {
        loading?.cancel()
        layer.opacity = 0
        if animated {
            Self.animate(layer, "opacity", from: 1, duration: 0.19)
        } else {
            stopAnimations()
        }
    }

    func clear() {
        guard loading != nil || !identifiers.isEmpty || previous != nil || layer.opacity != 1 else { return }
        loading?.cancel()
        loading = nil
        current.removeFromSuperlayer()
        previous?.removeFromSuperlayer()
        previous = nil
        icons = []
        identifiers = []
        active = nil
        overflow = 0
        layer.removeAllAnimations()
        layer.opacity = 1
        current = CALayer()
        layer.addSublayer(current)
    }

    func stopAnimations() {
        layer.removeAllAnimations()
        for row in [previous, current].compactMap({ $0 }) {
            row.removeAllAnimations()
            row.sublayers?.forEach { $0.removeAllAnimations() }
        }
    }

    private static func move(_ row: CALayer, from transform: CATransform3D, y: CGFloat, opacity: Float) {
        animate(row, "transform", from: transform, duration: 0.34)
        animate(row, "position.y", from: y, duration: 0.34)
        animate(row, "opacity", from: opacity, duration: 0.24)
    }

    static func animate(_ layer: CALayer, _ key: String, from: Any, duration: CFTimeInterval, delay: CFTimeInterval = 0) {
        let animation = CABasicAnimation(keyPath: key)
        if delay > 0 {
            animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
            animation.fillMode = .backwards
        }
        animation.fromValue = from
        animation.toValue = layer.value(forKeyPath: key)
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: key)
    }
}
