// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import Carbon.HIToolbox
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
    static let radius = FloatingPanelStyle.panelRadius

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

    /// The pill as drawn. The window shadow outlines a faint pill as strongly as a
    /// solid one, so in a panel it grows out of the magnifier where the sample fades in.
    static func material(width: CGFloat, progress: CGFloat, reduceMotion: Bool, inPanel: Bool) -> CGRect {
        let full = frame(width: width, progress: progress, reduceMotion: reduceMotion)
        let scale = inPanel ? min(1, max(0, progress * 3)) : 1
        return full.insetBy(dx: full.width * (1 - scale) / 2, dy: full.height * (1 - scale) / 2)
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

extension View {
    /// While a panel has the keyboard, macOS draws a wide shadow around its glass.
    /// The panel ends at the glass, so its square corners would cut that shadow off.
    /// Keep the glass only. The window shadow follows its outline.
    func clippedToPanel(radius: CGFloat = DetachedSearchGeometry.radius) -> some View {
        clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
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
                    presentation.panel?.invalidateShadow()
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
        let inPanel = presentation?.panel != nil
        let strength = min(1, max(0, progress * 3))
        let frame = DetachedSearchGeometry.material(width: width, progress: progress, reduceMotion: reduceMotion, inPanel: inPanel)
        Color.clear
            .frame(width: frame.width, height: frame.height)
            .dockGlass(appearance, radius: frame.height / 2, finish: finish)
            // The sample in Settings has no window of its own. It keeps the shadow of its glass.
            .clipShape(RoundedRectangle(cornerRadius: frame.height / 2, style: .continuous).inset(by: inPanel ? 0 : -100))
            .position(x: frame.midX, y: frame.midY)
            .opacity(inPanel ? (strength > 0 ? 1 : 0) : strength)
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

@MainActor final class DetachedSearchControl {
    let presentation = DetachedSearchPresentation()
    weak var host: DetachedSearchHost?

    func toggle() {
        if presentation.isOpen { host?.collapse() }
        else { host?.focusSearch() }
    }
}

/// The browsing responder owns the arrows until the user starts editing.
/// Give the very first text event to AppKit so input methods and dead keys
/// follow the same path as the rest of the query.
@MainActor class DetachedSearchHost: NSView {
    let field: PickerSearchField
    var presentation = DetachedSearchPresentation()

    init(field: PickerSearchField) {
        self.field = field
        super.init(frame: .zero)
        field.requestsInitialFocus = false
        field.onFocusChange = { [weak self] focused in
            if focused { self?.reveal() }
        }
        field.frame = bounds
        field.autoresizingMask = [.width, .height]
        addSubview(field)
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }

    /// False once the panel has its answer.
    var acceptsSearch: Bool { true }
    func clearQuery() {}
    /// Move the selection. Return false for a key that is not a direction.
    func navigate(with event: NSEvent) -> Bool { false }
    func choose() {}
    func cancel() { window?.cancelOperation(self) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, window.initialFirstResponder !== self else { return }
        window.initialFirstResponder = self
        window.makeFirstResponder(self)
    }

    private func reveal() {
        guard !presentation.isOpen, acceptsSearch else { return }
        (window as? WorkspacePanel)?.setSearchExpanded(true, tracking: presentation)
        presentation.isOpen = true
    }

    @discardableResult func focusSearch() -> Bool {
        guard acceptsSearch, let window, field.currentEditor() != nil || window.makeFirstResponder(field) else {
            return false
        }
        reveal()
        return true
    }

    func collapse() {
        guard let window, presentation.isOpen, acceptsSearch, window.makeFirstResponder(self) else { return }
        presentation.isOpen = false
        clearQuery()
    }

    func finishCollapse() {
        guard !presentation.isOpen else { return }
        (window as? WorkspacePanel)?.setSearchExpanded(false)
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control]) else { super.keyDown(with: event); return }
        if navigate(with: event) { return }
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter: choose()
        case kVK_Escape: cancel()
        default:
            if !beginTyping(event) { super.keyDown(with: event) }
        }
    }

    @discardableResult func beginTyping(_ event: NSEvent) -> Bool {
        guard !event.modifierFlags.contains(.function), let characters = event.characters,
              characters.isEmpty || characters.rangeOfCharacter(from: .controlCharacters) == nil,
              focusSearch(), let editor = field.currentEditor() as? NSTextView else { return false }
        editor.keyDown(with: event)
        return true
    }
}
