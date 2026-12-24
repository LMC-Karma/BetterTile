// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import QuartzCore
import SwiftUI

/// Display frames for a moving Desktop Bar. The clock runs only during a
/// motion and never reads the Dock. Each frame gets the time at which it
/// appears on screen.
@MainActor final class DesktopBarClock {
    typealias Frame = @MainActor (Double) -> Void
    /// Starts frames on a screen and returns how to stop them. Nil when the
    /// screen cannot deliver any. Tests supply their own frames.
    var makeFrames: @MainActor (NSScreen?, @escaping Frame) -> (() -> Void)? = DesktopBarClock.displayLink

    @MainActor private final class Target: NSObject {
        let frame: Frame
        init(_ frame: @escaping Frame) { self.frame = frame }
        @objc func tick(_ sender: CADisplayLink) { frame(sender.targetTimestamp) }
    }

    private var stopFrames: (() -> Void)?
    private var lastFrame = 0.0
    private var generation = 0
    var running: Bool { stopFrames != nil }

    @discardableResult
    func start(on screen: NSScreen?, now: Double, frame: @escaping Frame) -> Bool {
        guard !running else { return true }
        generation &+= 1
        lastFrame = now
        stopFrames = makeFrames(screen) { [weak self, generation] time in
            guard let self, self.generation == generation, running else { return }
            lastFrame = time
            frame(time)
        }
        return running
    }

    /// A sleeping or detached display can stop delivering frames.
    func isStalled(at now: Double) -> Bool { running && now > lastFrame + 0.25 }

    func stop() {
        stopFrames?()
        stopFrames = nil
    }

    private static func displayLink(on screen: NSScreen?, frame: @escaping Frame) -> (() -> Void)? {
        guard let screen else { return nil }
        let link = screen.displayLink(target: Target(frame), selector: #selector(Target.tick(_:)))
        let rate = Float(max(30, min(120, screen.maximumFramesPerSecond)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, rate), maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
        return { link.invalidate() }
    }

    isolated deinit { stop() }
}

/// The fold is the only animation owned by BetterTile. The entire surface
/// rides with the Dock, including its button when every other cell is hidden.
///
/// One spring drives a single progress value. The glass, its corners, the
/// content, the chevron and the pointer region all read that value, so they
/// move as one and a second click turns back from the current position.
struct FoldableDesktopBar: View {
    let placement: DockCompanionPlacement
    let items: [DesktopBarItem]
    let appearance: OverlayAppearance
    let finish: DesktopBarFinish
    @Binding var collapsed: Bool
    let visit: (NativeSpaceID) -> Void
    let open: (Bool) -> Void
    var navigation: DesktopBarNavigation?
    var requestKeyboard: (() -> Bool)?
    var finishKeyboard: (() -> Void)?
    var didSettle: ((Bool) -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var systemReducesMotion
    @Environment(\.desktopBarReducesMotion) private var reducesMotion

    private var reduceMotion: Bool { reducesMotion ?? systemReducesMotion }
    static let spring = Animation.spring(duration: 0.38, bounce: 0)
    static let fade = 0.16

    private var strip: some View {
        DesktopBar(placement: placement, items: items, visit: visit, open: open, navigation: navigation,
                   requestKeyboard: requestKeyboard, finishKeyboard: finishKeyboard)
            .frame(width: placement.barContent.size.width, height: placement.barContent.size.height)
    }

    var body: some View {
        if let fold = placement.fold(showsNumber: items.contains(where: \.current)) {
            ZStack {
                // Reduce Motion swaps two finished pictures with a short
                // fade. Otherwise this view keeps its identity and moves.
                surface(fold).id(reduceMotion && collapsed).transition(.opacity)
            }
            .animation(reduceMotion ? .easeInOut(duration: Self.fade) : Self.spring, value: collapsed)
            .task(id: collapsed) {
                guard reduceMotion, didSettle != nil else { return }
                try? await Task.sleep(for: .seconds(Self.fade + 0.05))
                if !Task.isCancelled { didSettle?(collapsed) }
            }
        } else {
            strip.desktopBarGlass(appearance, bar: placement.bar, finish: finish)
        }
    }

    private func surface(_ fold: DesktopBarFold) -> some View {
        let whole = fold.open.frame
        let body = placement.barContent
        let progress = collapsed ? 1.0 : 0
        return ZStack(alignment: .topLeading) {
            strip
                .environment(\.desktopBarFold, FoldPhase(fold: fold, progress: progress))
                .offset(x: body.minX - whole.minX, y: body.minY - whole.minY)
                .allowsHitTesting(!collapsed)
                .accessibilityHidden(collapsed)
            FoldChevron(progress: progress, fold: fold, collapsed: collapsed, outward: outward,
                        value: collapsed ? items.first(where: \.current)?.label ?? "" : "") { collapsed.toggle() }
            if let item = items.first(where: \.current), let number = fold.number {
                FoldNumber(progress: progress, fold: fold, item: item, target: number, source: currentCell)
            }
            FoldReturn(progress: progress, fold: fold) { collapsed.toggle() }
        }
        .frame(width: whole.size.width, height: whole.size.height, alignment: .topLeading)
        .modifier(FoldSurface(progress: progress, fold: fold, target: progress, bar: placement.bar,
                              appearance: appearance, finish: finish,
                              settled: reduceMotion ? nil : { if collapsed == $0 { didSettle?($0) } }))
    }

    /// One chevron of a closed bar points where the bar will open.
    private var outward: Double {
        switch (placement.anchor, placement.edge) {
        case (.afterDock, .bottom): 0
        case (_, .bottom): 180
        case (.afterDock, _): 90
        default: -90
        }
    }

    /// The highlight of the current desktop in the open bar. Nothing travels
    /// when the bar shows only its tools.
    private var currentCell: DesktopBarCell? {
        let bar = placement.bar
        guard bar.count == items.count, let index = items.firstIndex(where: \.current) else { return nil }
        let view = navigation?.viewport ?? DesktopBarViewport(bar)
        guard let slot = view.cells.first(where: { $0.id == index && $0.complete }),
              let center = placement.desktopCenter(at: index, in: view) else { return nil }
        return DesktopBarCell(metrics: bar, horizontal: placement.edge == .bottom, length: slot.length, center: center)
    }
}

struct FoldPhase {
    let fold: DesktopBarFold
    let progress: Double
}

extension EnvironmentValues {
    @Entry var desktopBarFold: FoldPhase? = nil
    /// Overrides the system setting, for tests.
    @Entry var desktopBarReducesMotion: Bool? = nil
    /// The second glass pane belongs to the open bar.
    @Entry var desktopBarReflects = true
}

extension View {
    /// Move and fade one piece of the open bar with the fold. `center` uses
    /// screen coordinates. A bar without a chevron stays as it is.
    /// `fills` marks a picture that fills its cell. It scales evenly with
    /// the bar, so two neighbors never overlap.
    func foldingPiece(at center: BTPoint, replaced: Bool = false, fills: Bool = false) -> some View {
        modifier(FoldingPiece(center: center, replaced: replaced, fills: fills))
    }
}

private struct FoldingPiece: ViewModifier {
    let center: BTPoint
    let replaced: Bool
    let fills: Bool
    @Environment(\.desktopBarFold) private var phase

    func body(content: Content) -> some View {
        content.modifier(Motion(progress: phase?.progress ?? 0, fold: phase?.fold, center: center, replaced: replaced, fills: fills))
    }

    private struct Motion: ViewModifier, Animatable {
        var progress: Double
        let fold: DesktopBarFold?
        let center: BTPoint
        let replaced: Bool
        let fills: Bool
        nonisolated var animatableData: Double {
            get { progress }
            set { progress = newValue }
        }

        func body(content: Content) -> some View {
            let piece = fold?.piece(at: center, progress: progress)
            content
                .scaleEffect(fills ? piece?.spacing ?? 1 : 1)
                .opacity(replaced ? (progress > 0 ? 0 : 1) : piece?.presence ?? 1)
                .offset(x: piece?.offset.x ?? 0, y: piece?.offset.y ?? 0)
        }
    }
}

/// The glass follows the exact size and corners on every frame. SwiftUI
/// cannot animate an AppKit corner radius, so compute both from the spring.
private struct FoldSurface: ViewModifier, Animatable {
    var progress: Double
    let fold: DesktopBarFold
    let target: Double
    let bar: DesktopBarMetrics
    let appearance: OverlayAppearance
    let finish: DesktopBarFinish
    let settled: ((Bool) -> Void)?
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let rest = fold.rest(at: progress)
        let whole = fold.open.frame
        let x = rest.frame.minX - whole.minX, y = rest.frame.minY - whole.minY
        let shape = RoundedRectangle(cornerRadius: rest.radius, style: .continuous)
        content
            .offset(x: -x, y: -y)
            .frame(width: rest.frame.size.width, height: rest.frame.size.height, alignment: .topLeading)
            .clipShape(shape)
            .contentShape(shape)
            .desktopBarGlass(appearance, bar: bar, finish: finish, foldedRadius: rest.radius)
            // Change panes while the shape moves fastest, never at rest.
            .environment(\.desktopBarReflects, progress < 0.5)
            .background {
                DesktopBarFoldRegion(radius: rest.radius, progress: progress, target: target, settled: settled)
                    .transaction { $0.animation = nil }
            }
            .offset(x: x, y: y)
            .frame(width: whole.size.width, height: whole.size.height, alignment: .topLeading)
    }
}

private struct FoldChevron: View, Animatable {
    var progress: Double
    let fold: DesktopBarFold
    let collapsed: Bool
    let outward: Double
    let value: String
    let toggle: () -> Void
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let rest = fold.rest(at: progress)
        let whole = fold.open.frame
        // The open button fills the end of the bar around its highlight.
        let t = min(1, max(0, progress))
        let button = DesktopBarFold.mix(openButton, fold.closed.frame, t)
        let name = collapsed ? "Expand Desktop Bar" : "Collapse Desktop Bar"
        Button(action: toggle) {
            glyph(rest, in: button)
                .frame(width: button.size.width, height: button.size.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(DockButtonStyle(
            radius: rest.highlightRadius,
            highlightSize: CGSize(width: rest.highlight.size.width, height: rest.highlight.size.height),
            highlightOffset: CGSize(width: rest.highlight.midX - button.midX, height: rest.highlight.midY - button.midY),
            // The end of the bar moves away from this button, and would cut
            // its background.
            stripHover: fold.pairs(at: progress) != nil && progress > 0 && progress < 1 ? false : nil))
        .accessibilityLabel(name)
        .accessibilityValue(value)
        .help(name)
        .offset(x: button.minX - whole.minX, y: button.minY - whole.minY)
    }

    /// Closed, a chevron points where the bar opens. Open, it points where
    /// the bar goes. A bar that folds around its center has two: a pair in
    /// the open bar, which leaves first, and one on each end of the glass,
    /// which arrives with the ends. They never cross the number.
    @ViewBuilder private func glyph(_ rest: DesktopBarFold.Rest, in button: BTRect) -> some View {
        let ends = fold.pairs(at: progress)
        if let ends {
            ZStack {
                pair(ends.open, up: 90, in: button).opacity(1 - min(1, max(0, progress / 0.22)))
                pair(ends.closed, up: -90, in: button).opacity(min(1, max(0, (progress - 0.55) / 0.35)))
            }
        } else {
            chevron(size: 12).rotationEffect(.degrees(outward + 180 * (1 - progress)))
                .position(x: rest.chevron.x - button.minX, y: rest.chevron.y - button.minY)
        }
    }

    private func pair(_ centers: (first: BTPoint, second: BTPoint), up: Double, in button: BTRect) -> some View {
        ZStack {
            chevron(size: 9).rotationEffect(.degrees(up))
                .position(x: centers.first.x - button.minX, y: centers.first.y - button.minY)
            chevron(size: 9).rotationEffect(.degrees(-up))
                .position(x: centers.second.x - button.minX, y: centers.second.y - button.minY)
        }
    }

    private func chevron(size: CGFloat) -> some View {
        Image(systemName: "chevron.right").font(.system(size: size, weight: .semibold))
    }

    /// The whole thickness of the bar, from its end to just past the highlight.
    private var openButton: BTRect {
        let whole = fold.open.frame, light = fold.open.highlight
        if fold.horizontal {
            let first = light.midX < whole.midX
            let length = first ? light.maxX - whole.minX : whole.maxX - light.minX
            return BTRect(x: first ? whole.minX : whole.maxX - length, y: whole.minY, width: length, height: whole.size.height)
        }
        let first = light.midY < whole.midY
        let length = first ? light.maxY - whole.minY : whole.maxY - light.minY
        return BTRect(x: whole.minX, y: first ? whole.minY : whole.maxY - length, width: whole.size.width, height: length)
    }
}

/// The current number leaves its cell and becomes the badge of the closed
/// bar. Its text scales evenly and never wraps, truncates or crossfades.
private struct FoldNumber: View, Animatable {
    var progress: Double
    let fold: DesktopBarFold
    let item: DesktopBarItem
    let target: BTRect
    let source: DesktopBarCell?
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    private static let fontSize = 13.0

    var body: some View {
        let t = min(1, max(0, progress))
        let whole = fold.open.frame
        let start = source.map {
            BTRect(x: $0.center.x - $0.highlight.width / 2, y: $0.center.y - $0.highlight.height / 2,
                   width: $0.highlight.width, height: $0.highlight.height)
        }
        let frame = start.map { DesktopBarFold.mix($0, target, t) } ?? target
        let radius = (source?.radius ?? 0) * (1 - t) + target.size.height * 0.48 * (source == nil ? 1 : t)
        let size = min(Self.fontSize, target.size.height * 0.56)
        // A plain number keeps one glyph all the way. A picture or a name
        // leaves first, then the number appears. Two numbers never overlap.
        let plain = source?.showsOnlyNumber(item) == true
        let early = 1 - min(1, t / 0.26), late = min(1, max(0, (t - 0.24) / 0.3))
        // The label can be larger than the badge. Keep it out of the layout,
        // so the selection always has the exact size of the frame.
        Color.clear.overlay {
            if let source {
                DesktopBarCellLabel(item: item, cell: source)
                    .fixedSize()
                    .scaleEffect(plain ? (source.fontSize * (1 - t) + size * t) / source.fontSize
                                 : min(1, frame.size.width / max(1, source.highlight.width) + 0.15))
                    .opacity(plain ? 1 : early)
            }
            if !plain {
                Text(String(item.number))
                    .font(.system(size: size, weight: .bold, design: .rounded)).monospacedDigit()
                    .fixedSize()
                    .opacity(source == nil ? 1 : late)
            }
        }
        .modifier(FoldInk())
        .frame(width: frame.size.width, height: frame.size.height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .modifier(SwitchingSelection(surface: .desktop, selected: true, radius: radius))
        .scaleEffect(source == nil ? 0.7 + 0.3 * late : 1)
        .opacity(source == nil ? late : progress > 0 ? 1 : 0)
        .offset(x: frame.minX - whole.minX, y: frame.minY - whole.minY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A solid selection needs the same ink as the current desktop's cell.
private struct FoldInk: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let solid = SwitchingSelection.solid(.desktop, contrast: contrast, reduceTransparency: reduceTransparency)
        content.foregroundStyle(solid ? Color(nsColor: PickerText.selectedLabelColor) : .primary)
    }
}

/// A closed bar opens under the pointer. Until the open bar rests, a second
/// click on the same spot turns the fold back instead of choosing the
/// desktop that arrives there.
private struct FoldReturn: View, Animatable {
    var progress: Double
    let fold: DesktopBarFold
    let toggle: () -> Void
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let place = fold.closed.frame, whole = fold.open.frame
        Color.clear
            .frame(width: place.size.width, height: place.size.height)
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            .offset(x: place.minX - whole.minX, y: place.minY - whole.minY)
            .allowsHitTesting(progress > 0 && progress < 1)
            .accessibilityHidden(true)
    }
}

/// Gives the panel the shape on screen for the pointer, and reports the
/// first frame at rest. A reversed fold never reports its abandoned end.
struct DesktopBarFoldRegion: NSViewRepresentable {
    let radius: CGFloat
    let progress: Double
    let target: Double
    let settled: ((Bool) -> Void)?

    func makeNSView(context: Context) -> Region { Region() }
    func updateNSView(_ view: Region, context: Context) {
        view.settled = settled
        view.update(radius: radius, progress: progress, target: target)
    }

    final class Region: NSView {
        private(set) var radius: CGFloat = 0
        private var target: Double?
        private var moving = false
        var settled: ((Bool) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        /// `point` uses the coordinates of `view`.
        func contains(_ point: NSPoint, from view: NSView) -> Bool {
            let point = convert(point, from: view)
            guard bounds.contains(point) else { return false }
            return RoundedRectangle(cornerRadius: radius, style: .continuous).covers(point, in: bounds)
        }

        func update(radius: CGFloat, progress: Double, target: Double) {
            self.radius = radius
            register()
            defer { self.target = target }
            if progress != target || self.target.map({ $0 != target }) == true { moving = true }
            guard moving, progress == target else { return }
            moving = false
            // Let this frame reach the screen before the panel shrinks.
            DispatchQueue.main.async { [weak self] in
                guard let self, !moving, self.target == target else { return }
                settled?(target == 1)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            register()
        }

        /// Reduce Motion keeps two pictures for a moment. The one that
        /// SwiftUI updated last is the one that stays.
        private func register() {
            var parent = superview
            while let view = parent, !(view is WorkspaceControlClipView) { parent = view.superview }
            (parent as? WorkspaceControlClipView)?.foldRegion = self
        }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            // The edge can cross a still pointer. Give the click to whatever
            // is under it now.
            (window as? WorkspacePanel)?.updatePointer(at: NSEvent.mouseLocation)
        }
    }
}
