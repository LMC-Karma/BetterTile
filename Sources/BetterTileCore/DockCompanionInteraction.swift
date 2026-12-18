// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

/// A moving Dock changes the control frame much more often than the list
/// of desktops. Sample the Dock briefly through its reveal and hide animations
/// without extending the deadline for the next desktop check.
public struct DockProbeSchedule: Sendable {
    public enum Read: Sendable { case none, dock, topology }

    private var nextTopology: BetterTileClock.Instant?
    private var settleUntil: BetterTileClock.Instant?
    private var wasNearDock = false
    private var lastMovement: BetterTileClock.Instant?

    public init() {}

    public mutating func invalidateTopology() { nextTopology = nil }

    public mutating func geometryChanged(at now: BetterTileClock.Instant) {
        settleUntil = now + .milliseconds(650)
    }

    public func isDue(at now: BetterTileClock.Instant) -> Bool {
        (nextTopology.map { now >= $0 } ?? true) || (settleUntil.map { now < $0 } ?? false)
    }

    /// Away from the Dock, a one-shot mouse monitor can wake the bar. Never
    /// sleep past a desktop-order check, even if the pointer stays still.
    public func idleDelay(at now: BetterTileClock.Instant) -> Duration? {
        guard !wasNearDock, !isDue(at: now), let nextTopology,
              let lastMovement, now >= lastMovement + .milliseconds(650) else { return nil }
        return min(.seconds(1), now.duration(to: nextTopology))
    }

    public mutating func read(at now: BetterTileClock.Instant, moved: Bool, nearDock: Bool,
                              overControl: Bool, trackingHover: Bool, deadlineReached: Bool) -> Read {
        if moved { lastMovement = now }
        if nearDock != wasNearDock {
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

/// A hover preview belongs to one Dock item. Only a click on BetterTile's
/// own control opens the drawer. The host supplies time and schedules deadlines.
public enum DockCompanionInteraction<Target: Equatable & Sendable>: Equatable, Sendable {
    case closed
    case dwelling(Target, until: BetterTileClock.Instant)
    case preview(Target, closeAt: BetterTileClock.Instant? = nil)
    case drawer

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
            default: self = .dwelling(target, until: now + .milliseconds(230))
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
