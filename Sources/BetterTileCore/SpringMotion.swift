import Foundation

/// Critical damping: a window never swings past its target. A fresh Glide
/// covers 95% of the travel in about 153 ms and 99% in about 217 ms. Each
/// component starts with the same normalized speed, so position and size stay
/// in sync and a docked edge does not move.
public enum SpringMotion {
    static let initialSpeed = 4.0
    public static let parameters = LayoutWheelLiquidSpring.Parameters(angularFrequency: 30, dampingRatio: 1)
}

/// One rectangle on the spring. A new target keeps the current frame and
/// velocity, so an interrupted motion continues without a jump.
public struct SpringMotionFrame: Equatable, Sendable {
    private var x: LayoutWheelLiquidSpring
    private var y: LayoutWheelLiquidSpring
    private var width: LayoutWheelLiquidSpring
    private var height: LayoutWheelLiquidSpring

    public init(from start: BTRect, to target: BTRect) {
        func track(_ from: Double, _ to: Double) -> LayoutWheelLiquidSpring {
            var spring = LayoutWheelLiquidSpring(value: from, target: to)
            spring.velocity = SpringMotion.initialSpeed * (to - from)
            return spring
        }
        x = track(start.minX, target.minX)
        y = track(start.minY, target.minY)
        width = track(start.size.width, target.size.width)
        height = track(start.size.height, target.size.height)
    }

    public var frame: BTRect {
        BTRect(x: x.value, y: y.value, width: max(0, width.value), height: max(0, height.value))
    }

    public var target: BTRect {
        BTRect(x: x.target, y: y.target, width: width.target, height: height.target)
    }

    /// Points per second on each component: x, y, width, height.
    public var velocity: [Double] { [x.velocity, y.velocity, width.velocity, height.velocity] }

    public mutating func retarget(_ target: BTRect) {
        x.target = target.minX
        y.target = target.minY
        width.target = target.size.width
        height.target = target.size.height
    }

    public mutating func advance(_ elapsed: Double) {
        x.advance(elapsed, SpringMotion.parameters)
        y.advance(elapsed, SpringMotion.parameters)
        width.advance(elapsed, SpringMotion.parameters)
        height.advance(elapsed, SpringMotion.parameters)
    }

    /// True when every component is within `distance` points of its target
    /// and slower than `speed` points per second.
    public func isSettled(distance: Double = 0.5, speed: Double = 30) -> Bool {
        [x, y, width, height].allSatisfy { $0.isSettled(tolerance: distance, velocityTolerance: speed) }
    }

    public mutating func settle() {
        x.settle()
        y.settle()
        width.settle()
        height.settle()
    }
}

/// Bounds of the temporary motion panel on one display.
/// Approved Glide scenes use the same bounds for the visible still.
public enum SpringMotionCover {
    /// A window's shadow reaches about this far past its frame.
    public static let shadowMargin = 48.0

    /// The smallest whole-point region of `display` that holds every target's
    /// part on that display, grown by `margin`. Nil when no target is there.
    public static func region(for targets: [BTRect], on display: BTRect,
                              margin: Double = shadowMargin) -> BTRect? {
        var minX = Double.infinity, minY = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity
        for target in targets {
            guard let part = target.intersection(display) else { continue }
            minX = min(minX, part.minX)
            minY = min(minY, part.minY)
            maxX = max(maxX, part.maxX)
            maxY = max(maxY, part.maxY)
        }
        guard minX < maxX, minY < maxY else { return nil }
        let x = max(display.minX, (minX - margin).rounded(.down))
        let y = max(display.minY, (minY - margin).rounded(.down))
        let right = min(display.maxX, (maxX + margin).rounded(.up))
        let bottom = min(display.maxY, (maxY + margin).rounded(.up))
        return BTRect(x: x, y: y, width: right - x, height: bottom - y)
    }

    /// Where the still must not cover the desktop: the departing windows.
    /// Each hole also lets the departing shadow disappear, up to halfway
    /// across the gap to the nearest destination. It never cuts into one.
    public static func holes(from sources: [BTRect], to targets: [BTRect]) -> [BTRect] {
        sources.map { source in
            let gap = targets.map { target in
                max(0, source.minX - target.maxX, target.minX - source.maxX,
                    source.minY - target.maxY, target.minY - source.maxY)
            }.min() ?? 0
            let margin = min(shadowMargin, (gap / 2).rounded(.down))
            return BTRect(x: source.minX - margin, y: source.minY - margin,
                          width: source.size.width + margin * 2, height: source.size.height + margin * 2)
        }
    }

    /// The still without its holes. The desktop is live in those holes once
    /// the real windows move. Each remaining rectangle is a crop of the same
    /// surface, so the compositor needs no full-size mask.
    public static func stationaryParts(in region: BTRect, holes: [BTRect]) -> [BTRect] {
        holes.reduce([region]) { cut($1, from: $0) }
    }

    /// True when the windows leave a place that no window goes to. The live
    /// desktop shows there, so the pictures must wait for the real windows. A
    /// strip no wider than `slack` does not count.
    public static func uncoversDesktop(_ moves: [(from: BTRect, to: BTRect)], slack: Double = 24) -> Bool {
        let left = moves.reduce(moves.map(\.from)) { cut($1.to, from: $0) }
        return left.contains { min($0.size.width, $0.size.height) > slack }
    }

    /// True when a window that leaves would show inside another window's
    /// target, because no moving picture covers that place on the way. A strip
    /// no wider than `slack` does not count: it is the moving gap between two
    /// neighbours that share an edge.
    public static func exposesNeighbour(_ moves: [(from: BTRect, to: BTRect)], slack: Double = 24) -> Bool {
        for progress in stride(from: 0.1, to: 1, by: 0.1) {
            func between(_ from: Double, _ to: Double) -> Double { from + (to - from) * progress }
            let pictures = moves.map { move in
                BTRect(x: between(move.from.minX, move.to.minX), y: between(move.from.minY, move.to.minY),
                       width: between(move.from.size.width, move.to.size.width),
                       height: between(move.from.size.height, move.to.size.height))
            }
            for (index, move) in moves.enumerated() {
                for (other, neighbour) in moves.enumerated() where other != index {
                    guard let shared = move.to.intersection(neighbour.from) else { continue }
                    let open = pictures.reduce([shared]) { cut($1, from: $0) }
                    if open.contains(where: { min($0.size.width, $0.size.height) > slack }) { return true }
                }
            }
        }
        return false
    }

    /// The parts of `parts` outside `hole`.
    private static func cut(_ hole: BTRect, from parts: [BTRect]) -> [BTRect] {
        parts.flatMap { part -> [BTRect] in
            guard let cut = part.intersection(hole) else { return [part] }
            return [
                BTRect(x: part.minX, y: part.minY, width: part.size.width, height: cut.minY - part.minY),
                BTRect(x: part.minX, y: cut.maxY, width: part.size.width, height: part.maxY - cut.maxY),
                BTRect(x: part.minX, y: cut.minY, width: cut.minX - part.minX, height: cut.size.height),
                BTRect(x: cut.maxX, y: cut.minY, width: part.maxX - cut.maxX, height: cut.size.height)
            ].filter { $0.size.width > 0 && $0.size.height > 0 }
        }
    }

    /// The part of a region's picture that shows `frame`, in unit
    /// coordinates measured from the top left.
    public static func unitRect(of frame: BTRect, in region: BTRect) -> BTRect {
        guard region.size.width > 0, region.size.height > 0 else { return BTRect(x: 0, y: 0, width: 1, height: 1) }
        return BTRect(x: (frame.minX - region.minX) / region.size.width, y: (frame.minY - region.minY) / region.size.height,
                      width: frame.size.width / region.size.width, height: frame.size.height / region.size.height)
    }

    /// Use the same edge tolerance for the first flight and for retargets.
    /// Recomputing an intersection can change the last bit of a third's width.
    public static func contains(_ display: BTRect, _ frame: BTRect) -> Bool {
        let slack = 0.5
        return frame.size.width > 0 && frame.size.height > 0
            && frame.minX >= display.minX - slack && frame.minY >= display.minY - slack
            && frame.maxX <= display.maxX + slack && frame.maxY <= display.maxY + slack
    }
}

/// The frames of one flight, for keyframes that Core Animation plays.
public struct SpringMotionPath: Equatable, Sendable {
    /// Samples per second, whatever the display's rate.
    public static let rate = 120.0
    /// The frames of each window at a fixed rate. The first is the current
    /// frame and the last is the target.
    public let frames: [WindowID: [BTRect]]
    public let duration: Double

    public init(frames: [WindowID: [BTRect]], duration: Double) {
        self.frames = frames
        self.duration = duration
    }

    /// The way of flying windows during the next `steps` samples.
    public init(continuing springs: [WindowID: SpringMotionFrame], steps: Int) {
        let step = 1 / Self.rate
        frames = springs.mapValues { spring in
            var spring = spring
            return [spring.frame] + (0..<max(0, steps)).map { _ in
                spring.advance(step)
                return spring.frame
            }
        }
        duration = Double(max(0, steps)) * step
    }

    /// This way, and then `next`. Both have the same sample rate. The last
    /// frame here is the first frame there.
    public func followed(by next: Self) -> Self {
        let steps = Int((duration * Self.rate).rounded())
        return Self(frames: next.frames.reduce(into: [:]) { result, track in
            let lead = frames[track.key]?.dropLast() ?? []
            let missing = track.value.first.map { Array(repeating: $0, count: max(0, steps - lead.count)) } ?? []
            result[track.key] = missing + lead + track.value
        }, duration: duration + next.duration)
    }
}

/// The timeline of one motion: it has no window-system effects.
///
/// The pictures fly on the spring. When they have settled, the session asks
/// for the real frames until each window has landed, has stopped short of its
/// frame, or a timeout passes.
public struct SpringMotionSession: Equatable, Sendable {
    public struct Window: Equatable, Sendable {
        public var id: WindowID
        public var to: BTRect
        fileprivate var spring: SpringMotionFrame

        /// - Parameter flying: The window's spring in an earlier motion. The
        ///   picture then continues from its place with its speed.
        public init(id: WindowID, from: BTRect, to: BTRect, flying: SpringMotionFrame? = nil) {
            self.id = id
            self.to = to
            spring = flying ?? SpringMotionFrame(from: from, to: to)
            spring.retarget(to)
        }
    }

    public struct Timing: Equatable, Sendable {
        /// A flight that has not settled by then ends at its target.
        public var maximumFlight = 1.0
        /// A window within this many points of its frame has landed.
        public var landingTolerance = 3.0
        /// A window that keeps another frame this long after its move has
        /// stopped short, for example at its minimum size.
        public var stallTime = 0.25
        /// The overlay lifts this long after the pictures settled, landed or not.
        public var landingTimeout = 0.5

        public init() {}
    }

    public enum Phase: Equatable, Sendable {
        case flying
        case landing(elapsed: Double)
        case finished
    }

    private struct Track: Equatable, Sendable {
        var id: WindowID
        var spring: SpringMotionFrame
        var observed: BTRect?
        var landed = false
    }

    /// Sums of times are not exact; a limit counts as reached this close to it.
    private static let timeSlack = 1e-9

    public let timing: Timing
    public private(set) var phase: Phase = .flying
    /// The flight from the newest start or retarget to the targets.
    public private(set) var path = SpringMotionPath(frames: [:], duration: 0)
    private var tracks: [Track]
    /// Seconds since the newest start or retarget.
    private var elapsed = 0.0

    public init(windows: [Window], timing: Timing = Timing()) {
        self.timing = timing
        tracks = windows.map { Track(id: $0.id, spring: $0.spring) }
        if windows.isEmpty { phase = .finished }
        plan()
    }

    public var isFinished: Bool { phase == .finished }
    public var windowIDs: [WindowID] { tracks.map(\.id) }

    /// The picture frame of each window, in the order given at the start.
    public var frames: [(id: WindowID, frame: BTRect)] { tracks.map { ($0.id, $0.spring.frame) } }
    public var targets: [WindowID: BTRect] {
        Dictionary(tracks.map { ($0.id, $0.spring.target) }, uniquingKeysWith: { first, _ in first })
    }

    /// The window's place and speed now, to continue it in another motion.
    public func spring(of id: WindowID) -> SpringMotionFrame? { tracks.first { $0.id == id }?.spring }

    /// Seconds until the pictures settle. Zero while landing.
    public var remainingFlight: Double { phase == .flying ? max(0, path.duration - elapsed) : 0 }

    private mutating func plan() {
        elapsed = 0
        let step = 1 / SpringMotionPath.rate
        var springs = tracks.map(\.spring)
        var samples = springs.map { [$0.frame] }
        var count = 0
        while !springs.allSatisfy({ $0.isSettled() }), Double(count) * step < timing.maximumFlight - Self.timeSlack {
            count += 1
            for index in springs.indices {
                springs[index].advance(step)
                samples[index].append(springs[index].frame)
            }
        }
        for index in springs.indices { samples[index][count] = springs[index].target }
        path = SpringMotionPath(frames: Dictionary(zip(tracks.map(\.id), samples), uniquingKeysWith: { first, _ in first }),
                                duration: Double(count) * step)
    }

    /// Moves the timeline forward.
    /// - Returns: True when the caller must report the real frames with `observe`.
    public mutating func advance(by time: Double) -> Bool {
        let time = time.isFinite ? max(0, time) : 0
        switch phase {
        case .flying:
            elapsed += time
            guard elapsed >= path.duration - Self.timeSlack else {
                for index in tracks.indices { tracks[index].spring.advance(time) }
                return false
            }
            for index in tracks.indices { tracks[index].spring.settle() }
            phase = .landing(elapsed: 0)
            return true
        case let .landing(waited):
            elapsed += time
            if waited + time >= timing.landingTimeout - Self.timeSlack {
                phase = .finished
                return false
            }
            phase = .landing(elapsed: waited + time)
            return true
        case .finished:
            return false
        }
    }

    /// Reports the real frames while landing. A window without a frame has
    /// closed and no longer holds the overlay.
    public mutating func observe(_ actual: [WindowID: BTRect]) {
        guard case .landing = phase else { return }
        let stalled = elapsed >= timing.stallTime - Self.timeSlack
        for index in tracks.indices where !tracks[index].landed {
            guard let frame = actual[tracks[index].id] else {
                tracks[index].landed = true
                continue
            }
            if frame.approximatelyEquals(tracks[index].spring.target, tolerance: timing.landingTolerance) {
                tracks[index].landed = true
            } else if stalled, let previous = tracks[index].observed,
                      frame.approximatelyEquals(previous, tolerance: 0.5) {
                tracks[index].landed = true
            }
            tracks[index].observed = frame
        }
        if tracks.allSatisfy(\.landed) { phase = .finished }
    }

    /// Sends windows of this session to new frames from where their pictures
    /// are now, with their current velocity.
    /// - Returns: False when the session has finished or does not hold one of
    ///   the windows. The caller then starts a new motion.
    public mutating func retarget(_ targets: [WindowID: BTRect]) -> Bool {
        guard !isFinished, !targets.isEmpty,
              targets.keys.allSatisfy({ id in tracks.contains { $0.id == id } }) else { return false }
        for index in tracks.indices {
            tracks[index].landed = false
            tracks[index].observed = nil
            if let target = targets[tracks[index].id] { tracks[index].spring.retarget(target) }
        }
        phase = .flying
        plan()
        return true
    }
}
