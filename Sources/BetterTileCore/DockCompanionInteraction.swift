// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Foundation

/// A moving Dock changes the control frame much more often than the list
/// of desktops. Sample the Dock briefly through its reveal and hide animations
/// without extending the deadline for the next desktop check.
public struct DockProbeSchedule: Sendable {
    public enum Read: Sendable { case none, dock, topology }

    /// Keep checking the pointer briefly during an approach. The movement
    /// listener can take over immediately after this interval.
    public static let pointerFollowTime: Duration = .milliseconds(125)

    private var nextTopology: BetterTileClock.Instant?
    private var settleUntil: BetterTileClock.Instant?
    private var lastGeometry: BTRect?
    private var lastTile: BTRect?
    private var rapidUntil: BetterTileClock.Instant?
    private var wasNearDock = false
    private var lastMovement: BetterTileClock.Instant?

    public init() {}

    public mutating func invalidateTopology() { nextTopology = nil }

    public mutating func geometryChanged(at now: BetterTileClock.Instant) {
        settleUntil = now + .milliseconds(650)
    }

    /// Feed the raw list and hit tile, including partial slides. Identical samples
    /// (including repeated misses) must not keep a stationary Dock awake.
    public mutating func recordGeometry(_ frame: BTRect?, tile: BTRect? = nil, at now: BetterTileClock.Instant) {
        guard frame != lastGeometry || tile != lastTile else { return }
        lastGeometry = frame
        lastTile = tile
        rapidUntil = now + .milliseconds(160)
        geometryChanged(at: now)
    }

    /// Cap the host's normal sleep only while following a transition. Check
    /// less often while waiting for auto-hide to start than during the slide.
    public func followDelay(at now: BetterTileClock.Instant) -> Duration? {
        guard let settleUntil, now < settleUntil else { return nil }
        if let rapidUntil, now < rapidUntil { return .milliseconds(16) }
        return .milliseconds(40)
    }

    public func isDue(at now: BetterTileClock.Instant) -> Bool {
        (nextTopology.map { now >= $0 } ?? true) || (settleUntil.map { now < $0 } ?? false)
    }

    /// Once the Dock settles, a one-shot mouse monitor can wake the bar. Never
    /// sleep past a desktop-order check, even if the pointer stays still.
    public func idleDelay(at now: BetterTileClock.Instant) -> Duration? {
        guard !isDue(at: now), let nextTopology,
              let lastMovement, now >= lastMovement + Self.pointerFollowTime else { return nil }
        return min(.seconds(1), now.duration(to: nextTopology))
    }

    public mutating func read(at now: BetterTileClock.Instant, moved: Bool, nearDock: Bool,
                              overControl: Bool, trackingHover: Bool, deadlineReached: Bool) -> Read {
        if moved { lastMovement = now }
        if nearDock != wasNearDock || (nearDock && moved) {
            wasNearDock = nearDock
            geometryChanged(at: now)
        }
        if nextTopology.map({ now >= $0 }) ?? true {
            nextTopology = now + .seconds(3)
            return .topology
        }
        if deadlineReached || (moved && (nearDock || overControl || trackingHover))
            || settleUntil.map({ now < $0 }) == true {
            return .dock
        }
        return .none
    }
}

/// A position reported by the Dock during a reveal, hide or reversal.
/// Use the list's distance to its own edge. No wall clock or easing curve
/// drives the bar. Coordinates are top-left screen points throughout.
public struct DockSlide: Equatable, Sendable {
    public let shown: BTRect
    public let screen: BTRect
    public let edge: DockCompanionPlacement.Edge
    public let progress: Double
    public let fullyInside: Bool

    public init?(dock: BTRect, tracking: BTRect?, screens: [BTRect]) {
        guard dock.size.width >= 16, dock.size.height >= 16, dock.size.width != dock.size.height,
              dock.minX.isFinite, dock.maxX.isFinite, dock.minY.isFinite, dock.maxY.isFinite else { return nil }
        let matches = screens.compactMap { Self.measure(dock, on: $0, tracking: tracking) }
        guard matches.count == 1, let only = matches.first else { return nil }
        self = only
    }

    private init(shown: BTRect, screen: BTRect, edge: DockCompanionPlacement.Edge,
                 remaining: Double, distance: Double, thickness: Double) {
        self.shown = shown
        self.screen = screen
        self.edge = edge
        progress = 1 - max(0, remaining) / distance
        fullyInside = remaining >= thickness
    }

    private static func measure(_ dock: BTRect, on screen: BTRect, tracking: BTRect?) -> Self? {
        guard !screen.isEmpty, screen.minX.isFinite, screen.minY.isFinite,
              screen.maxX.isFinite, screen.maxY.isFinite else { return nil }
        let edge: DockCompanionPlacement.Edge
        let remaining: Double
        let thickness: Double
        let measured: Double?
        let reference = tracking.flatMap { frame -> BTRect? in
            guard frame.size == dock.size, screen.contains(frame.origin),
                  screen.contains(.init(x: frame.maxX, y: frame.maxY)) else { return nil }
            return frame
        }
        if dock.size.width > dock.size.height {
            guard dock.minX >= screen.minX, dock.maxX <= screen.maxX else { return nil }
            edge = .bottom
            thickness = dock.size.height
            remaining = screen.maxY - dock.minY
            measured = reference.flatMap { $0.minX == dock.minX ? screen.maxY - $0.minY : nil }
        } else {
            guard dock.minY >= screen.minY, dock.maxY <= screen.maxY else { return nil }
            thickness = dock.size.width
            if dock.midX < screen.midX {
                edge = .left
                remaining = dock.maxX - screen.minX
                measured = reference.flatMap { $0.minY == dock.minY ? $0.maxX - screen.minX : nil }
            } else {
                edge = .right
                remaining = screen.maxX - dock.minX
                measured = reference.flatMap { $0.minY == dock.minY ? screen.maxX - $0.minX : nil }
            }
        }
        guard remaining >= -2 else { return nil }
        // A cold launch with the Dock hidden has no fully shown list yet.
        // Project only across a single known edge. The first complete
        // measurement replaces this provisional 10 pt list inset.
        let distance: Double
        if let measured, (thickness...thickness + 12).contains(measured) {
            distance = measured
        } else {
            guard remaining < thickness else { return nil }
            distance = thickness + 10
        }
        guard remaining < distance else { return nil }
        let travel = distance - remaining
        // The known list is exact. Adding the travel back can miss it by a
        // rounding error, and the owner compares the two for equality.
        let shown = distance == measured ? reference ?? dock
            : dock.offsetBy(dx: edge == .left ? travel : edge == .right ? -travel : 0,
                            dy: edge == .bottom ? -travel : 0)
        guard screen.contains(shown.origin), screen.contains(.init(x: shown.maxX, y: shown.maxY)) else { return nil }
        return Self(shown: shown, screen: screen, edge: edge, remaining: remaining,
                    distance: distance, thickness: thickness)
    }

    public struct Viewport: Equatable, Sendable {
        public let content: BTRect
        public let visible: BTRect

        public init(content: BTRect, visible: BTRect) {
            self.content = content
            self.visible = visible
        }
    }

    /// Match the Dock's visible fraction, even for custom thicknesses.
    /// Independent side handles never ride the moving Dock.
    public func viewport(for placement: DockCompanionPlacement, region: BTRect? = nil) -> Viewport? {
        guard progress < 1, placement.besideDock, placement.edge == edge else { return nil }
        return Self.viewport(for: placement, hidden: progress, on: screen, region: region)
    }

    /// The bar with `hidden` of its way to the screen edge behind it. 0 is
    /// the resting place. With `scale`, the content moves in whole pixels.
    /// A window moves in whole points, so its leading edge rounds outward and
    /// the content keeps its fraction inside the window.
    public static func viewport(for placement: DockCompanionPlacement, hidden: Double, on screen: BTRect,
                                region: BTRect? = nil, scale: Double? = nil) -> Viewport? {
        guard hidden < 1 else { return nil }
        let control = placement.control
        // The first or last point of a slide can map to less than one
        // point of bar travel. AppKit cannot present that slice. Keep a
        // single point inside the clipping edge until the list disappears.
        func pixel(_ value: Double) -> Double { scale.map { (value * $0).rounded() / $0 } ?? value }
        var dx = 0.0, dy = 0.0
        switch placement.edge {
        case .bottom: dy = min(pixel((screen.maxY - control.minY) * hidden), screen.maxY - control.minY - 1)
        case .right: dx = min(pixel((screen.maxX - control.minX) * hidden), screen.maxX - control.minX - 1)
        case .left: dx = max(pixel((screen.minX - control.maxX) * hidden), screen.minX - control.maxX + 1)
        }
        let content = control.offsetBy(dx: dx, dy: dy)
        guard var visible = (region ?? control).offsetBy(dx: dx, dy: dy).intersection(screen),
              !visible.isEmpty else { return nil }
        if scale != nil, dx != 0 || dy != 0 {
            let left = placement.edge == .right ? visible.minX.rounded(.down) : visible.minX
            let right = placement.edge == .left ? visible.maxX.rounded(.up) : visible.maxX
            let top = placement.edge == .bottom ? visible.minY.rounded(.down) : visible.minY
            visible = BTRect(x: left, y: top, width: right - left, height: visible.maxY - top)
        }
        return Viewport(content: content, visible: visible)
    }
}

/// Where the Desktop Bar is drawn between its resting place (0) and the
/// screen edge (1). Dock samples arrive late, unevenly and sometimes not at
/// all. They set the course. Every display frame asks for a position of its
/// own, so no frame waits for a sample, and position and speed never jump.
/// Times are seconds on the display link's clock.
public struct DesktopBarSlide: Sendable {
    public private(set) var hidden: Double
    /// Screen edges per second. Positive moves toward the screen edge.
    public private(set) var velocity = 0.0
    public private(set) var isMoving = false
    /// Reduce Motion: the same value drives a short fade at the resting place.
    public private(set) var fades = false

    private enum Course: Equatable { case end(Double), dock }
    private var course: Course
    private var stiffness = 21.0
    private var time = 0.0
    private var samples: [(time: Double, hidden: Double)] = []
    private var line = (time: 0.0, hidden: 0.0, velocity: 0.0)

    public static let fadeDuration = 0.15
    /// Old samples say nothing about the speed after a pause.
    private static let memory = 0.055
    /// Trust the last known speed this long without another sample.
    private static let horizon = 0.05

    public init(hidden: Double = 0) {
        self.hidden = hidden
        course = .end(hidden)
    }

    /// The end this slide is heading for. Nil while the Dock is mid-way
    /// and gives no direction yet.
    public var destination: Double? {
        switch course {
        case let .end(end): return end
        case .dock:
            if let last = samples.last?.hidden, last <= 0 || last >= 1 { return last <= 0 ? 0 : 1 }
            return line.velocity > 0 ? 1 : line.velocity < 0 ? 0 : nil
        }
    }

    /// A position the Dock reported at `sampled`. The same position again
    /// is news too: the Dock has stopped there.
    public mutating func follow(_ position: Double, sampled: Double, now: Double, fades: Bool = false) {
        guard position.isFinite, sampled.isFinite, now.isFinite else { return }
        let position = min(1, max(0, position))
        if fades {
            let previous = samples.last?.hidden ?? hidden
            samples = [(sampled, position)]
            let end: Double? = position <= 0 ? 0 : position >= 1 ? 1
                : position < previous ? 0 : position > previous ? 1 : nil
            if let end { settle(to: end, now: now, fades: true) }
            return
        }
        if case let .end(end) = course {
            samples.removeAll()
            // The Dock left this end since the last check. Take its speed
            // from there, so the bar does not wait for a second sample.
            if !isMoving, hidden == end, position != end, abs(position - end) < 0.2 {
                samples = [(sampled - 0.022, end)]
            }
        }
        self.fades = false
        if let last = samples.last {
            guard sampled > last.time else { return }
            // Far short of the prediction, the Dock is turning around or has
            // stopped. Rounding and ordinary braking stay within this limit.
            let short = (line.hidden + line.velocity * (sampled - line.time) - position) * (line.velocity < 0 ? -1 : 1)
            if short > 0.025 + (sampled - last.time) { samples = [last] }
            // The time at rest says nothing about the speed after it.
            if last.hidden == 0 || last.hidden == 1, position != last.hidden { samples = [last] }
        }
        samples.append((sampled, position))
        samples.removeAll { sampled - $0.time > Self.memory }
        line = Self.fit(samples)
        course = .dock
        if !isMoving, !hasArrived, abs(hidden - position) > 0.0005 || line.velocity != 0 { begin(at: now) }
    }

    /// The bar can reach an end a moment before the Dock's last sample. It
    /// waits there instead of going back for a frame. Only a Dock that turns
    /// around, or is clearly elsewhere, moves it again.
    private var hasArrived: Bool {
        guard course == .dock, hidden == 0 || hidden == 1, abs(line.hidden - hidden) < 0.1 else { return false }
        return hidden == 1 ? line.velocity >= 0 : line.velocity <= 0
    }

    /// Finish on the bar's own curve, for example when it has no Dock to
    /// follow. `quick` ends a slide that is already almost there.
    public mutating func settle(to end: Double, now: Double, fades: Bool = false) {
        let end = end < 0.5 ? 0.0 : 1.0
        // A Dock slide that already arrives keeps its own, tighter course.
        if course == .end(end), self.fades == fades || !isMoving { return }
        if course == .dock, !fades, isMoving, samples.last?.hidden == end { return }
        stiffness = course == .dock && abs(hidden - end) < 0.12 ? 60 : 21
        course = .end(end)
        samples.removeAll()
        self.fades = fades
        if fades { velocity = 0 }
        if hidden != end || velocity != 0 { if !isMoving { begin(at: now) } }
    }

    /// Place the bar without motion.
    public mutating func jump(to end: Double) { self = Self(hidden: end) }

    /// No display frames arrive. Go to the end of the current course.
    public mutating func finish() {
        guard isMoving else { return }
        jump(to: destination ?? (hidden < 0.5 ? 0 : 1))
    }

    private mutating func begin(at now: Double) {
        isMoving = true
        time = now
    }

    /// Move to the time at which the next frame appears on screen.
    public mutating func advance(to next: Double) {
        guard isMoving, next.isFinite, next > time else { return }
        let elapsed = min(next - time, 0.1)
        if fades, case let .end(end) = course {
            let step = elapsed / Self.fadeDuration
            hidden = end == 0 ? max(0, hidden - step) : min(1, hidden + step)
            time = next
            if hidden == end { isMoving = false }
            return
        }
        if hasArrived {
            velocity = 0
            time = next
            isMoving = false
            return
        }
        let from = target(at: next - elapsed), to = target(at: next)
        // The gap to the course decays with critical damping. A small gap is
        // sampling noise and closes within a few frames. A wide one, such as
        // a bar that joins a slide late, takes longer than a glance.
        let gap = hidden - from.position
        let rate = course == .dock ? max(22, 200 / (1 + 8 * abs(gap))) : stiffness
        let next = (time: next, step: LayoutWheelLiquidSpring.step(
            displacement: gap, velocity: velocity - from.velocity, elapsed: elapsed,
            .init(angularFrequency: rate, dampingRatio: 1)))
        hidden = to.position + next.step.displacement
        velocity = to.velocity + next.step.velocity
        time = next.time
        if hidden <= 0 || hidden >= 1 {
            // Never travel past either end.
            hidden = hidden <= 0 ? 0 : 1
            if hidden == 0 ? velocity < 0 : velocity > 0 { velocity = 0 }
        }
        guard to.velocity == 0, abs(hidden - to.position) < 0.002, abs(velocity) < 0.06 else { return }
        hidden = to.position
        velocity = 0
        isMoving = false
    }

    private func target(at time: Double) -> (position: Double, velocity: Double) {
        switch course {
        case let .end(end): return (end, 0)
        case .dock:
            if let last = samples.last?.hidden, last <= 0 || last >= 1 { return (last, 0) }
            let ahead = time - line.time
            let position = line.hidden + line.velocity * min(ahead, Self.horizon)
            if position <= 0 || position >= 1 { return (position <= 0 ? 0 : 1, 0) }
            return (position, ahead < Self.horizon ? line.velocity : 0)
        }
    }

    /// The course at the last sample. Recent samples weigh more, so the
    /// speed follows the Dock's acceleration without copying its jitter.
    private static func fit(_ samples: [(time: Double, hidden: Double)]) -> (time: Double, hidden: Double, velocity: Double) {
        guard let last = samples.last else { return (0, 0, 0) }
        guard samples.count > 1 else { return (last.time, last.hidden, 0) }
        var w = 0.0, t = 0.0, p = 0.0
        for sample in samples {
            let weight = exp((sample.time - last.time) / 0.010)
            w += weight
            t += weight * (sample.time - last.time)
            p += weight * sample.hidden
        }
        t /= w
        p /= w
        var spread = 0.0, slope = 0.0
        for sample in samples {
            let weight = exp((sample.time - last.time) / 0.010), dt = sample.time - last.time - t
            spread += weight * dt * dt
            slope += weight * dt * (sample.hidden - p)
        }
        guard spread > 1e-9 else { return (last.time, last.hidden, 0) }
        slope /= spread
        // Slower than 100 ms from end to end is still quicker than any Dock.
        slope = abs(slope) < 0.01 ? 0 : min(10, max(-10, slope))
        return (last.time, p - slope * t, slope)
    }
}

/// A hover preview belongs to one Dock item. Only a click on BetterTile's
/// own control opens the drawer. The host supplies time and schedules deadlines.
public enum DockCompanionInteraction<Target: Equatable & Sendable>: Equatable, Sendable {
    case closed
    case dwelling(Target, until: BetterTileClock.Instant)
    case preview(Target, closeAt: BetterTileClock.Instant? = nil)
    case drawer

    /// How long the pointer rests on one target before its preview opens.
    public static var dwell: Duration { .milliseconds(230) }
    /// A pointer that was not still for this long can be crossing the target.
    /// After it, the rest of the dwell can prepare the preview.
    public static var crossing: Duration { .milliseconds(50) }

    /// The target to prepare, and when. Nil unless the pointer dwells.
    public var preparation: (target: Target, at: BetterTileClock.Instant)? {
        guard case let .dwelling(target, until) = self else { return nil }
        return (target, until - Self.dwell + Self.crossing)
    }

    public var deadline: BetterTileClock.Instant? {
        switch self {
        case .dwelling(_, let until): until
        case .preview(_, let closeAt): closeAt
        case .closed, .drawer: nil
        }
    }

    /// Pass the same target over its preview, and nil in the gap between them.
    public mutating func hover(_ target: Target?, at now: BetterTileClock.Instant) {
        guard self != .drawer else { return }
        advance(to: now)
        if let target {
            switch self {
            case .dwelling(let current, _) where target == current: break
            case .preview(let current, _) where target == current: self = .preview(target)
            default: self = .dwelling(target, until: now + Self.dwell)
            }
        } else {
            switch self {
            case .dwelling: self = .closed
            case .preview(let current, nil): self = .preview(current, closeAt: now + .milliseconds(200))
            default: break
            }
        }
    }

    public mutating func advance(to now: BetterTileClock.Instant) {
        guard let deadline, now >= deadline else { return }
        if case .dwelling(let target, _) = self {
            self = .preview(target)
        } else {
            self = .closed
        }
    }

    public mutating func clickCompanion() {
        self = self == .drawer ? .closed : .drawer
    }
}

/// How long the pointer has been in one place. An ordinary pass over the Dock
/// can take longer than `crossing` on one wide item, so time over the item
/// alone does not show that the user chose it.
public struct PointerRest: Sendable {
    /// A hand on a mouse is never quite still.
    public static let slack = 4.0

    private var place: BTPoint?
    private var since: BetterTileClock.Instant?

    public init() {}

    public mutating func track(_ point: BTPoint, at now: BetterTileClock.Instant) {
        if let place, hypot(point.x - place.x, point.y - place.y) <= Self.slack { return }
        place = point
        since = now
    }

    /// The earliest time that counts as a rest of `duration`.
    public func reaches(_ duration: Duration) -> BetterTileClock.Instant? { since.map { $0 + duration } }
}

/// Keep a previously visible destination reachable as the Dock retreats.
/// Only travel toward the bar extends the brief crossing interval. A parked
/// or partially revealed bar cannot start a crossing.
public struct DesktopBarApproach: Sendable {
    private var lastDistance: Double?
    private var until: BetterTileClock.Instant?

    public init() {}

    public mutating func track(_ point: BTPoint, from dock: BTRect, to bar: BTRect, on screen: BTRect,
                               retreating: Bool, at now: BetterTileClock.Instant) -> Bool {
        guard screen.contains(point), !dock.isEmpty, !bar.isEmpty else {
            self = Self()
            return false
        }
        let x = max(0, bar.minX - point.x, point.x - bar.maxX)
        let y = max(0, bar.minY - point.y, point.y - bar.maxY)
        let distance = x * x + y * y
        if distance == 0 || !retreating && dock.insetBy(dx: -10, dy: -10).contains(point) {
            lastDistance = distance
            until = now + .milliseconds(220)
            return distance == 0
        }
        guard let previous = lastDistance, let deadline = until, now < deadline,
              distance <= previous + 4 else {
            self = Self()
            return false
        }
        if distance < previous {
            lastDistance = distance
            until = now + .milliseconds(220)
        }
        return true
    }
}
