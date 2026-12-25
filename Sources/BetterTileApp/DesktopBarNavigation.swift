// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Observation
import SwiftUI

/// Browsing changes only the viewport. A separate click or Return supplies
/// an index to the owner of the original, verified desktop list.
@MainActor @Observable final class DesktopBarNavigation {
    private(set) var viewport: DesktopBarViewport
    private(set) var selected: Int?
    // The overflow overlay owns pointer input. Recheck the point against the
    // current viewport even when scrolling moves cells under a still pointer.
    var pointer: CGPoint?
    var hovered: Int? { pointer.flatMap { index(at: $0) } }
    let horizontal: Bool
    private let changed: () -> Void
    private let clock: BetterTileClock
    @ObservationIgnored private var press: (point: CGPoint, index: Int?, origin: DesktopBarViewport)?
    @ObservationIgnored private var dragged = false
    @ObservationIgnored private var accumulated = 0.0
    @ObservationIgnored private var didPage = false
    @ObservationIgnored private var settle: Task<Void, Never>?

    init(_ placement: DockCompanionPlacement, current: Int,
         clock: BetterTileClock = .live, changed: @escaping () -> Void = {}) {
        self.clock = clock
        viewport = DesktopBarViewport(placement.bar, current: current)
        horizontal = placement.edge == .bottom
        self.changed = changed
    }

    isolated deinit { settle?.cancel() }

    func reset(current: Int) {
        cancelInput()
        viewport = DesktopBarViewport(viewport.metrics, current: current)
    }

    /// Another desktop is current. Move the strip only when it is out of
    /// view, so the numbers under the pointer stay.
    func follow(current: Int) {
        cancelInput()
        viewport.reveal(current)
    }

    func cancelInput() {
        settle?.cancel()
        settle = nil
        selected = nil
        press = nil
        accumulated = 0
        didPage = false
        viewport.settle()
    }

    func step(_ forward: Bool, usingKeyboard: Bool = false) {
        cancelInput()
        viewport.step(forward: forward)
        if usingKeyboard { selected = viewport.cells.first?.id }
        changed()
    }

    func beginKeyboard() {
        // Settle the strip before choosing a cell. A wheel task left alive
        // here would erase the new Return target at the end of its delay.
        if settle != nil || press != nil { finishScroll() }
        selected = viewport.cells.first(where: \.complete)?.id
    }

    func endKeyboard() { selected = nil }

    func move(_ key: KeyEquivalent) {
        if selected == nil { beginKeyboard() }
        let count = viewport.metrics.count
        guard count > 0 else { return }
        let old = selected ?? viewport.cells.first?.id ?? 0
        let across = viewport.mode == .pages ? viewport.cellsPerLine : 1
        let along = viewport.mode == .pages ? 1 : 2
        let target: Int
        switch key {
        case .rightArrow: target = old + (horizontal ? along : across)
        case .leftArrow: target = old - (horizontal ? along : across)
        case .downArrow: target = old + (horizontal ? across : along)
        case .upArrow: target = old - (horizontal ? across : along)
        case .home: target = 0
        case .end: target = count - 1
        case .pageUp, .pageDown: step(key == .pageDown, usingKeyboard: true); return
        default: return
        }
        selected = min(count - 1, max(0, target))
        if let selected { viewport.reveal(selected) }
        changed()
    }

    /// Use the larger axis so a mouse with one wheel also travels a row.
    /// One trackpad swipe turns one page, including its momentum events.
    func wheel(delta: Double, precise: Bool, began: Bool = false, momentum: Bool = false) {
        guard delta.isFinite, viewport.metrics.overflows else { return }
        if selected != nil && (momentum || delta == 0) { return }
        if began { accumulated = 0; didPage = false }
        if !precise {
            if delta != 0 { step(delta > 0) }
            return
        }
        selected = nil
        press = nil
        if viewport.mode == .scroll {
            viewport.scroll(by: delta)
            changed()
        } else if !didPage {
            accumulated += delta
            if abs(accumulated) >= 18 {
                viewport.step(forward: accumulated > 0)
                didPage = true
                changed()
            }
        }
        settle?.cancel()
        settle = Task { @MainActor [weak self, clock] in
            do { try await clock.sleep(for: .milliseconds(130)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.finishScroll()
        }
    }

    func finishScroll() {
        let moving = viewport.position != viewport.position.rounded()
        cancelInput()
        if moving { changed() }
    }

    private func index(at point: CGPoint) -> Int? {
        viewport.index(at: (horizontal ? point.x : point.y) + DesktopBarMetrics.inset,
                       across: (horizontal ? point.y : point.x) + viewport.metrics.crossInset)
    }

    func down(_ point: CGPoint) {
        let moving = viewport.position != viewport.position.rounded()
        cancelInput()
        dragged = moving
        press = (point, index(at: point), viewport)
    }

    func drag(_ point: CGPoint) {
        guard let press else { return }
        let dx = press.point.x - point.x
        let dy = press.point.y - point.y
        guard dragged || hypot(dx, dy) >= 5 else { return }
        dragged = true
        let delta = horizontal ? dx : dy
        var next = press.origin
        if next.mode == .scroll { next.scroll(by: delta) }
        else if abs(delta) >= 18 { next.step(forward: delta > 0) }
        if viewport != next {
            viewport = next
            changed()
        }
    }

    func up(_ point: CGPoint) -> Int? {
        guard let press else { return nil }
        drag(point)
        defer { finishScroll() }
        guard !dragged, press.origin == viewport, index(at: point) == press.index else { return nil }
        return press.index
    }
}

/// Receive gestures only over the cells in an overflowing strip. Buttons
/// underneath remain the accessibility elements. No event monitor or input
/// permission is needed to page, scroll or drag.
struct DesktopBarStripInput: NSViewRepresentable {
    let navigation: DesktopBarNavigation
    let choose: (Int) -> Void

    func makeNSView(context: Context) -> Strip { Strip() }
    func updateNSView(_ view: Strip, context: Context) {
        if view.navigation !== navigation { view.navigation?.cancelInput() }
        view.navigation = navigation
        view.choose = choose
    }

    final class Strip: NSView {
        weak var navigation: DesktopBarNavigation?
        var choose: ((Int) -> Void)?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func isAccessibilityElement() -> Bool { false }
        override func mouseDown(with event: NSEvent) { navigation?.down(convert(event.locationInWindow, from: nil)) }
        override func mouseDragged(with event: NSEvent) { navigation?.drag(convert(event.locationInWindow, from: nil)) }
        override func mouseUp(with event: NSEvent) {
            if let index = navigation?.up(convert(event.locationInWindow, from: nil)) { choose?(index) }
        }
        override func scrollWheel(with event: NSEvent) {
            let x = event.scrollingDeltaX, y = event.scrollingDeltaY
            navigation?.wheel(delta: abs(x) > abs(y) ? -x : -y, precise: event.hasPreciseScrollingDeltas,
                              began: event.phase.contains(.began), momentum: !event.momentumPhase.isEmpty)
        }
    }
}
