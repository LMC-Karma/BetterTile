// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI

/// The two pickers share presentation only. Each keeps its own query, matching,
/// keyboard commands and dismissal policy.
@MainActor @Observable final class DetachedSearchPresentation {
    // The panel reads the interpolated shape without publishing animation
    // ticks to the query, results or native text field.
    @ObservationIgnored weak var panel: WorkspacePanel?
    private(set) var revision: UInt64 = 0
    var isOpen = false {
        didSet { if isOpen != oldValue { revision &+= 1 } }
    }
}

/// AppKit and SwiftUI use the same two shapes. There is never material in
/// the ten points between them, including on a reversed animation.
enum DetachedSearchGeometry {
    static let height: CGFloat = 40
    static let space: CGFloat = height + 10
    static let radius: CGFloat = 22

    static func width(in panel: CGFloat) -> CGFloat { min(400, panel) }

    /// SwiftUI coordinates inside the detached band. Expand from the end
    /// nearest the magnifier, with a small lift towards the center.
    static func frame(width: CGFloat, progress: CGFloat, reduceMotion: Bool) -> CGRect {
        let t = reduceMotion ? 1 : min(1, max(0, progress))
        let initial = min(28, width)
        let size = initial + (self.width(in: width) - initial) * t
        let h = 28 + (height - 28) * t
        let x = max(0, width - 26 - initial / 2) * (1 - t) + (width - self.width(in: width)) / 2 * t
        return CGRect(x: x, y: height - h, width: size, height: h)
    }

    /// In AppKit window coordinates, with the content anchored at the bottom.
    static func contains(_ point: CGPoint, body: CGRect, expanded: Bool, material: CGRect? = nil) -> Bool {
        if body.contains(point) {
            return RoundedRectangle(cornerRadius: radius, style: .continuous).covers(point, in: body)
        }
        guard expanded else { return false }
        let band = material ?? frame(width: body.width, progress: 1, reduceMotion: false)
        let pill = CGRect(x: body.minX + band.minX, y: body.maxY + space - band.maxY,
                          width: band.width, height: band.height)
        return !pill.isEmpty && pill.contains(point) && RoundedRectangle(cornerRadius: pill.height / 2, style: .continuous)
            .covers(point, in: pill)
    }
}

extension RoundedRectangle {
    /// SwiftUI's `Path.contains` calls some inner points of a continuous
    /// rounded rectangle outside (macOS 27.0.1), which leaves dead spots for
    /// the pointer. `CGPath` answers correctly for the same outline.
    func covers(_ point: CGPoint, in rect: CGRect) -> Bool { path(in: rect).cgPath.contains(point) }
}

struct DetachedSearch<Editor: View>: ViewModifier {
    let presentation: DetachedSearchPresentation
    let width: CGFloat
    let appearance: OverlayAppearance
    let finish: DesktopBarFinish
    let didCollapse: () -> Void
    @ViewBuilder let editor: () -> Editor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 0

    func body(content: Content) -> some View {
        let open = presentation.isOpen
        content
            .overlay(alignment: .top) {
                ZStack {
                    DetachedSearchMaterial(progress: progress, width: width, appearance: appearance,
                                           finish: finish, reduceMotion: reduceMotion, presentation: presentation)
                        .allowsHitTesting(false)
                    // The native field is always at its final size. Deliver
                    // input immediately, fade in once the material is behind it.
                    editor()
                        .frame(height: PickerMaterial.searchHeight)
                        .padding(.horizontal, 9)
                        .frame(width: DetachedSearchGeometry.width(in: width))
                        .modifier(DetachedSearchInk(progress: open ? progress : 0, width: width))
                        .allowsHitTesting(open)
                        .accessibilityHidden(!open)
                        .transition(.identity)
                }
                .frame(width: width, height: DetachedSearchGeometry.height)
                .offset(y: -DetachedSearchGeometry.space)
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .onChange(of: presentation.revision, initial: true) { _, revision in
                let target: CGFloat = open ? 1 : 0
                guard !reduceMotion, progress != target else {
                    progress = target
                    if !open && revision != 0 { didCollapse() }
                    return
                }
                withAnimation(.timingCurve(0.2, 0.82, 0.25, 1, duration: open ? 0.26 : 0.18),
                              completionCriteria: .removed) {
                    progress = target
                } completion: {
                    if !open && presentation.revision == revision { didCollapse() }
                }
            }
    }
}

/// The field becomes visible only once the expanding pill covers the
/// magnifier. A fixed delay would show text on bare wallpaper on a slow frame.
private struct DetachedSearchInk: ViewModifier, Animatable {
    nonisolated var progress: CGFloat
    let width: CGFloat
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let current = DetachedSearchGeometry.frame(width: width, progress: progress, reduceMotion: false)
        let inset = (width - DetachedSearchGeometry.width(in: width)) / 2
        content.opacity(max(0, min(progress, 1 - (current.minX - inset) / 16)))
    }
}

struct DetachedSearchMaterial: View, Animatable {
    nonisolated var progress: CGFloat
    let width: CGFloat
    let appearance: OverlayAppearance
    let finish: DesktopBarFinish
    let reduceMotion: Bool
    var presentation: DetachedSearchPresentation?

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let frame = DetachedSearchGeometry.frame(width: width, progress: progress, reduceMotion: reduceMotion)
        Color.clear
            .frame(width: frame.width, height: frame.height)
            .dockGlass(appearance, radius: frame.height / 2, finish: finish)
            .position(x: frame.midX, y: frame.midY)
            .opacity(min(1, progress * 3))
            .onChange(of: progress > 0 ? frame : .zero, initial: true) { _, band in
                presentation?.panel?.updateSearchMaterial(band)
            }
    }
}

struct DetachedSearchButton: View {
    let showsField: Bool
    let prompt: String
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let label = showsField ? "Close search" : prompt
        Button(action: action) {
            Image(systemName: showsField ? "xmark" : "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: showsField)
                .frame(width: 30, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(DockButtonStyle(radius: 14))
        .focusable(false)
        .accessibilityLabel(label).help(label)
    }
}
