// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
@preconcurrency import ApplicationServices
import BetterTileCore

/// One read of the Dock. No list or hovered item survives between samples.
@MainActor
public final class DockCompanionObserver {
    public struct Sample: Equatable, Sendable {
        public let dock: BTRect
        public let hoveredBundleID: String?
        /// Valid only for the hit on this sample. Magnification may move the tile.
        public let hoveredFrame: BTRect?

        /// Only a previously observed Dock sliding out through its own edge.
        public let isHiding: Bool

        public init(dock: BTRect, hoveredBundleID: String?, hoveredFrame: BTRect? = nil, isHiding: Bool = false) {
            self.dock = dock
            self.hoveredBundleID = hoveredBundleID
            self.hoveredFrame = hoveredFrame
            self.isHiding = isHiding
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
    private static let childLimit = 4
    private static let timeout: Float = 0.01

    /// Both the pointer and the AX list frame use global top-left logical points.
    public func sample(pointer: BTPoint?, screens: [NSScreen] = NSScreen.screens,
                       tracking visibleDock: BTRect? = nil) -> Sample? {
        guard AXIsProcessTrusted() else { return nil }
        let docks = NSRunningApplication.runningApplications(withBundleIdentifier: DockSession.bundleIdentifier)
        guard docks.count == 1, let dock = docks.first, !dock.isTerminated, dock.isFinishedLaunching,
              let main = screens.first?.frame else { return nil }
        let pid = dock.processIdentifier
        guard let start = DockSession.startTime(pid: pid) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var children: CFArray?
        guard AXUIElementSetMessagingTimeout(app, Self.timeout) == .success,
              AXUIElementCopyAttributeValues(
                  app, kAXChildrenAttribute as CFString, 0, Self.childLimit + 1, &children
              ) == .success, let children = children as? [AXUIElement] else { return nil }

        return Self.read(
            pointer: pointer,
            screens: screens.map { CoordinateConverter.toTopLeft($0.frame, mainScreenFrame: main) },
            children: children, tracking: visibleDock,
            attributes: Self.attributes,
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

    static func read<Element: AnyObject>(
        pointer: BTPoint?, screens: [BTRect], children: [Element],
        tracking visibleDock: BTRect? = nil, attributes: (Element, [String]) -> [Any]?,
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
        if let visibleDock, isHiding(list.frame, from: visibleDock, on: screens) {
            guard isCurrent() else { return nil }
            return Sample(dock: list.frame, hoveredBundleID: nil, isHiding: true)
        }
        guard isVisible(list.frame, on: screens) else { return nil }

        var hovered: String?
        var tile: BTRect?
        if let pointer, list.frame.contains(pointer) {
            guard let hit = hitTest(pointer) else { return nil }
            if !CFEqual(hit, list.element) {
                guard let values = attributes(hit, [kAXRoleAttribute, kAXSubroleAttribute, kAXParentAttribute]),
                      values.count == 3, values[0] as? String == kAXDockItemRole,
                      CFEqual(values[2] as AnyObject, list.element) else { return nil }
                guard let subrole = values[1] as? String, !subrole.isEmpty,
                      subrole != kAXSeparatorDockItemSubrole else { return nil }
                if subrole == kAXApplicationDockItemSubrole {
                    // Geometry shares the existing URL read. Never enumerate the other Dock tiles.
                    guard let item = attributes(hit, [kAXURLAttribute, kAXPositionAttribute, kAXSizeAttribute]),
                          let url = item.first as? URL,
                          url.isFileURL, (url.host ?? "").isEmpty, url.pathExtension.lowercased() == "app"
                    else { return nil }
                    hovered = bundleID(url)
                    if hovered != nil, item.count == 3, let rect = frame(position: item[1], size: item[2]),
                       !rect.isEmpty, rect.maxX.isFinite, rect.maxY.isFinite, rect.contains(pointer),
                       rect.intersection(list.frame) != nil, screens.contains(where: { screen in
                           screen.contains(rect.origin) && screen.contains(.init(x: rect.maxX, y: rect.maxY))
                       }) {
                        tile = rect
                    }
                }
            }
        }
        guard isCurrent() else { return nil }
        return Sample(dock: list.frame, hoveredBundleID: hovered, hoveredFrame: tile)
    }

    // Keep a clicked drawer usable as the Dock auto-hides. A failed AX read,
    // a changed display or a different list must still dismiss everything.
    private static func isHiding(_ frame: BTRect, from previous: BTRect, on screens: [BTRect]) -> Bool {
        guard frame.size == previous.size, frame != previous, isVisible(previous, on: screens) else { return false }
        return screens.contains { screen in
            guard screen.contains(previous.origin), screen.contains(.init(x: previous.maxX, y: previous.maxY)) else {
                return false
            }
            if frame.size.width > frame.size.height {
                return screen.maxY - previous.maxY <= 12 && frame.minX == previous.minX
                    && frame.minY > previous.minY && frame.minY <= screen.maxY + 2
            }
            guard frame.minY == previous.minY else { return false }
            if previous.minX - screen.minX <= 12 {
                return frame.minX < previous.minX && frame.maxX >= screen.minX - 2
            }
            return screen.maxX - previous.maxX <= 12 && frame.minX > previous.minX && frame.minX <= screen.maxX + 2
        }
    }

    private static func isVisible(_ frame: BTRect, on screens: [BTRect]) -> Bool {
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

    private static func attributes(_ element: AXUIElement, _ names: [String]) -> [Any]? {
        var values: CFArray?
        guard AXUIElementSetMessagingTimeout(element, timeout) == .success,
              AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values) == .success
        else { return nil }
        return values as? [Any]
    }

    private static func frame(position: Any, size: Any) -> BTRect? {
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard CFGetTypeID(position as CFTypeRef) == AXValueGetTypeID(),
              CFGetTypeID(size as CFTypeRef) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return BTRect(x: origin.x, y: origin.y, width: extent.width, height: extent.height)
    }
}
