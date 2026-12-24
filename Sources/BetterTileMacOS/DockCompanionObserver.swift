// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
@preconcurrency import ApplicationServices
import BetterTileCore
import QuartzCore

/// One read of the Dock. No list or hovered item survives between samples.
@MainActor
public final class DockCompanionObserver {
    public struct Sample: Equatable, Sendable {
        public let dock: BTRect
        public let hoveredBundleID: String?
        /// Valid only for the hit on this sample. Magnification may move the tile.
        public let hoveredFrame: BTRect?

        /// Partial and hidden frames are for visual tracking only.
        public let slide: DockSlide?
        public var isHiding: Bool { slide != nil }

        public init(dock: BTRect, hoveredBundleID: String?, hoveredFrame: BTRect? = nil, slide: DockSlide? = nil) {
            self.dock = dock
            self.hoveredBundleID = hoveredBundleID
            self.hoveredFrame = hoveredFrame
            self.slide = slide
        }
    }

    public init() {}

    // Install only after the pointer settles away from the Dock. The first
    // movement removes both monitors. Neither listener reads the event.
    var observeMovement: (@escaping @MainActor () -> Void) -> (() -> Void)? = { moved in
        let motion: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        guard let global = NSEvent.addGlobalMonitorForEvents(matching: motion, handler: { _ in
            MainActor.assumeIsolated { moved() }
        }) else { return nil }
        guard let local = NSEvent.addLocalMonitorForEvents(matching: motion, handler: { event in
            MainActor.assumeIsolated { moved() }
            return event
        }) else { NSEvent.removeMonitor(global); return nil }
        return { NSEvent.removeMonitor(global); NSEvent.removeMonitor(local) }
    }
    private var removeMovement: (() -> Void)?
    private var movementGeneration = 0

    isolated deinit { removeMovement?() }

    public func wakeOnMovement(_ wake: @escaping @MainActor () -> Void) -> Bool {
        guard removeMovement == nil else { return true }
        let generation = movementGeneration
        removeMovement = observeMovement { [weak self] in
            guard let self, generation == movementGeneration, stopWaitingForMovement() else { return }
            wake()
        }
        return removeMovement != nil
    }

    @discardableResult public func stopWaitingForMovement() -> Bool {
        guard let removeMovement else { return false }
        self.removeMovement = nil
        movementGeneration &+= 1
        removeMovement()
        return true
    }

    // Read one extra child to detect truncation. Never walk the Dock's tiles.
    private nonisolated static let childLimit = 4
    private nonisolated static let timeout: Float = 0.01

    /// Everything one read needs. The pointer, the screens and the AX list
    /// frame use global top-left logical points.
    /// With app hover off, track the hit tile's bounds without requesting its URL.
    public struct Request: Equatable, Sendable {
        public let pointer: BTPoint?
        public let screens: [BTRect]
        public let tracking: BTRect?
        public let resolveApplication: Bool
        public let followMotion: Bool

        public init(pointer: BTPoint?, screens: [BTRect], tracking: BTRect? = nil,
                    resolveApplication: Bool = true, followMotion: Bool = false) {
            self.pointer = pointer
            self.screens = screens
            self.tracking = tracking
            self.resolveApplication = resolveApplication
            self.followMotion = followMotion
        }
    }

    /// A sample and the moment the Dock reported its position, in seconds on
    /// the display link's clock (`CACurrentMediaTime`).
    public struct Reading: Sendable {
        public let sample: Sample?
        public let time: Double

        public init(sample: Sample?, time: Double) {
            self.sample = sample
            self.time = time
        }
    }

    /// A busy Dock can hold a read for several 10 ms timeouts. The reads run
    /// on their own queue, so the main thread keeps drawing meanwhile.
    private actor Reader {
        private let queue = DispatchSerialQueue(label: "BetterTile.DockReader", qos: .userInteractive)
        nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
        func read(_ request: Request) -> Reading { DockCompanionObserver.sample(request) }
    }
    private let reader = Reader()

    public func read(_ request: Request) async -> Reading { await reader.read(request) }

    private nonisolated static func sample(_ request: Request) -> Reading {
        var time = CACurrentMediaTime()
        let sample = sample(request) { time = $0 }
        return Reading(sample: sample, time: time)
    }

    private nonisolated static func sample(_ request: Request, positioned: (Double) -> Void) -> Sample? {
        guard AXIsProcessTrusted() else { return nil }
        let docks = NSRunningApplication.runningApplications(withBundleIdentifier: DockSession.bundleIdentifier)
        guard docks.count == 1, let dock = docks.first, !dock.isTerminated, dock.isFinishedLaunching,
              !request.screens.isEmpty else { return nil }
        let pid = dock.processIdentifier
        guard let start = DockSession.startTime(pid: pid) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var children: CFArray?
        guard AXUIElementSetMessagingTimeout(app, Self.timeout) == .success,
              AXUIElementCopyAttributeValues(
                  app, kAXChildrenAttribute as CFString, 0, Self.childLimit + 1, &children
              ) == .success, let children = children as? [AXUIElement] else { return nil }

        return Self.read(
            pointer: request.pointer, screens: request.screens, children: children,
            tracking: request.tracking, resolveApplication: request.resolveApplication,
            followMotion: request.followMotion,
            attributes: { element, names in
                let start = CACurrentMediaTime()
                let values = Self.attributes(element, names)
                // Only the children have a role without a parent. The Dock
                // answered somewhere between the call and its return.
                if names.count == 3 { positioned((start + CACurrentMediaTime()) / 2) }
                return values
            },
            hitTest: { point in
                var hit: AXUIElement?
                guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success
                else { return nil }
                return hit
            },
            bundleID: { url in
                // Match the running app without opening any file named by the Dock.
                NSWorkspace.shared.runningApplications.first {
                    !$0.isTerminated && $0.bundleURL?.path == url.path
                }?.bundleIdentifier
            },
            isCurrent: {
                guard !dock.isTerminated, let now = DockSession.startTime(pid: pid) else { return false }
                return now.tv_sec == start.tv_sec && now.tv_usec == start.tv_usec
            }
        )
    }

    nonisolated static func read<Element: AnyObject>(
        pointer: BTPoint?, screens: [BTRect], children: [Element],
        tracking visibleDock: BTRect? = nil, resolveApplication: Bool = true, followMotion: Bool = false,
        attributes: (Element, [String]) -> [Any]?,
        hitTest: (BTPoint) -> Element?,
        bundleID: (URL) -> String?,
        isCurrent: () -> Bool
    ) -> Sample? {
        guard children.count <= childLimit else { return nil }
        var list: (element: Element, frame: BTRect)?
        for child in children {
            guard let values = attributes(child, [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute]),
                  values.count == 3, let role = values[0] as? String,
                  !role.isEmpty, role != kAXMenuRole, role != kAXMenuItemRole else { return nil }
            guard role == kAXListRole else { continue }
            guard list == nil, let frame = frame(position: values[1], size: values[2]) else { return nil }
            list = (child, frame)
        }
        guard let list else { return nil }
        if visibleDock != list.frame, let slide = DockSlide(dock: list.frame, tracking: visibleDock, screens: screens),
           followMotion || (!slide.fullyInside && visibleDock == slide.shown && isVisible(slide.shown, on: screens)) {
            guard isCurrent() else { return nil }
            return Sample(dock: list.frame, hoveredBundleID: nil, slide: slide)
        }
        guard isVisible(list.frame, on: screens) else { return nil }

        // A magnified tile can extend beyond the list. Probe only near the
        // list and require fresh, overlapping geometry for any outside hit.
        let idle = Sample(dock: list.frame, hoveredBundleID: nil)
        guard let pointer, list.frame.insetBy(dx: -128, dy: -128).contains(pointer) else {
            return isCurrent() ? idle : nil
        }
        let inside = list.frame.contains(pointer)
        guard let hit = hitTest(pointer) else { return !inside && isCurrent() ? idle : nil }
        if CFEqual(hit, list.element) { return isCurrent() ? idle : nil }

        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXParentAttribute, kAXPositionAttribute, kAXSizeAttribute]
        guard let values = attributes(hit, names), values.count == names.count,
              values[0] as? String == kAXDockItemRole, CFEqual(values[2] as AnyObject, list.element),
              let subrole = values[1] as? String, !subrole.isEmpty else {
            return !inside && isCurrent() ? idle : nil
        }
        // Crossing a separator clears the hover without flashing the bar.
        if subrole == kAXSeparatorDockItemSubrole { return isCurrent() ? idle : nil }

        var tile: BTRect?
        if let rect = frame(position: values[3], size: values[4]),
           !rect.isEmpty, rect.maxX.isFinite, rect.maxY.isFinite, rect.contains(pointer),
           rect.intersection(list.frame) != nil, screens.contains(where: { screen in
               screen.contains(rect.origin) && screen.contains(.init(x: rect.maxX, y: rect.maxY))
           }) {
            tile = rect
        }
        guard inside || tile != nil else { return isCurrent() ? idle : nil }
        var hovered: String?
        if resolveApplication && subrole == kAXApplicationDockItemSubrole {
            guard let url = attributes(hit, [kAXURLAttribute])?.first as? URL,
                  url.isFileURL, (url.host ?? "").isEmpty, url.pathExtension.lowercased() == "app"
            else { return nil }
            hovered = bundleID(url)
        }
        guard isCurrent() else { return nil }
        return Sample(dock: list.frame, hoveredBundleID: hovered, hoveredFrame: tile)
    }

    private nonisolated static func isVisible(_ frame: BTRect, on screens: [BTRect]) -> Bool {
        guard frame.size.width >= 16, frame.size.height >= 16,
              frame.minX.isFinite, frame.minY.isFinite, frame.maxX.isFinite, frame.maxY.isFinite
        else { return false }
        // A hidden list can lie entirely on the other side of a display seam.
        // Reject a list flush against the outside of another display, too.
        for screen in screens {
            if frame.minY == screen.maxY && screen.minX <= frame.midX && frame.midX <= screen.maxX { return false }
            if (frame.minX == screen.maxX || frame.maxX == screen.minX)
                && screen.minY <= frame.midY && frame.midY <= screen.maxY { return false }
        }
        return screens.contains {
            $0.contains(frame.origin) && $0.contains(BTPoint(x: frame.maxX, y: frame.maxY))
        }
    }

    private nonisolated static func attributes(_ element: AXUIElement, _ names: [String]) -> [Any]? {
        var values: CFArray?
        guard AXUIElementSetMessagingTimeout(element, timeout) == .success,
              AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values) == .success
        else { return nil }
        return values as? [Any]
    }

    private nonisolated static func frame(position: Any, size: Any) -> BTRect? {
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard CFGetTypeID(position as CFTypeRef) == AXValueGetTypeID(),
              CFGetTypeID(size as CFTypeRef) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return BTRect(x: origin.x, y: origin.y, width: extent.width, height: extent.height)
    }
}
