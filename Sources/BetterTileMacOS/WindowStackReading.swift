import AppKit
import BetterTileCore

@MainActor
public protocol WindowStackReading {
    func onScreenStack(labeling ids: Set<WindowID>) -> [SeamStackEntry]?
    /// The frames WindowServer shows for these windows. An application can
    /// report a new Accessibility frame before it draws at that size; these
    /// frames are what the user sees. Nil when unavailable.
    func windowServerFrames(for ids: Set<WindowID>) -> [WindowID: BTRect]?
    /// What WindowServer knows about these windows: whether each is on
    /// screen, and its owner process. It asks no application, so a hung or
    /// stopped application cannot block it. A window WindowServer does not
    /// know, or whose identity is not exact, is left out. Nil when
    /// unavailable.
    func windowServerPresence(for ids: Set<WindowID>) -> [WindowID: WindowServerPresence]?
}

public extension WindowStackReading {
    func windowServerFrames(for ids: Set<WindowID>) -> [WindowID: BTRect]? { nil }
    func windowServerPresence(for ids: Set<WindowID>) -> [WindowID: WindowServerPresence]? { nil }
}

/// One window as WindowServer shows it, without its application.
public struct WindowServerPresence: Hashable, Sendable {
    public var isOnScreen: Bool
    public var processIdentifier: Int32

    public init(isOnScreen: Bool, processIdentifier: Int32) {
        self.isOnScreen = isOnScreen
        self.processIdentifier = processIdentifier
    }
}

/// Reads only the five public fields needed for seam coverage.
enum SeamStackRecord {
    static func parseStack(
        _ records: [NSDictionary], identities: WindowIdentityRegistry, labeling ids: Set<WindowID>
    ) -> [SeamStackEntry]? {
        // Without the exact join, a layout member looks like a foreign cover.
        var requested = Set<CGWindowID>(minimumCapacity: ids.count)
        for id in ids {
            guard let number = identities.exactWindowID(for: id) else { return nil }
            requested.insert(number)
        }
        guard !records.isEmpty else { return [] }

        var present = Set<CGWindowID>()
        let entries = records.compactMap { record in
            // Only layout members need a registry search. Keep other
            // windows in stacking order because they can cover the seam.
            parse(value: { record[$0] }, shouldLabel: { number in
                guard requested.contains(number) else { return false }
                present.insert(number)
                return true
            }) { number in
                guard let id = identities.windowID(forExactWindowID: number), ids.contains(id) else { return nil }
                return identities.records[id]
            }
        }
        // An inactive tab may be absent. If present, a managed window must
        // have a valid frame and its recorded owner.
        let labeled = Set(entries.lazy.compactMap(\.windowID))
        guard ids.allSatisfy({ id in
            labeled.contains(id) || identities.exactWindowID(for: id).map(present.contains) == false
        }) else { return nil }
        return entries
    }

    static func parse(
        value: (CFString) -> Any?, shouldLabel: (CGWindowID) -> Bool,
        identityForNumber: (CGWindowID) -> WindowIdentityRecord?
    ) -> SeamStackEntry? {
        guard let number = (value(kCGWindowNumber) as? NSNumber)?.uint32Value else { return nil }
        // Even malformed records count when checking for a missing label.
        let requested = shouldLabel(number)
        guard let owner = value(kCGWindowOwnerPID) as? NSNumber,
              let layer = value(kCGWindowLayer) as? NSNumber,
              let bounds = value(kCGWindowBounds) as? NSDictionary,
              let x = bounds["X" as NSString] as? Double, let y = bounds["Y" as NSString] as? Double,
              let width = bounds["Width" as NSString] as? Double, let height = bounds["Height" as NSString] as? Double,
              x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0
        else { return nil }
        let identity = requested ? identityForNumber(number) : nil
        let windowID = identity?.application.processIdentifier == owner.int32Value ? identity?.windowID : nil
        return SeamStackEntry(
            windowID: windowID,
            processIdentifier: owner.int32Value, layer: layer.intValue,
            alpha: (value(kCGWindowAlpha) as? NSNumber)?.doubleValue ?? 1,
            frame: BTRect(x: x, y: y, width: width, height: height)
        )
    }
}
