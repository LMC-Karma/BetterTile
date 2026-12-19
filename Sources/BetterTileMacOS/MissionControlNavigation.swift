// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Carbon.HIToolbox

/// Press Add at most once per missing desktop. A timed-out press may still
/// have succeeded. Never repeat it or attempt to remove a desktop.
@MainActor
struct MissionControlNavigation {
    enum Button: Equatable { case add, desktop(Int) }
    enum Attempt { case loading, issued, cancelled }
    var snapshot: () -> DesktopNavigation?
    var open: () -> Bool
    var press: (Button, DesktopNavigation) -> Attempt
    var pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(70)) }

    func run(from origin: NativeSpaceID, destination: NativeSpaceID?) async -> NativeSpaceID? {
        guard !Task.isCancelled, let initial = snapshot(), initial.current == origin,
              destination.map(initial.order.contains) ?? initial.canAdd else { return nil }
        if destination == initial.current { return destination }
        guard open() else { return nil }
        var expected = initial
        var target = destination
        var added = false
        var selected = false
        for _ in 0..<45 {
            do { try await pause() } catch { return nil }
            guard !Task.isCancelled else { return nil }
            // macOS can omit the current Space during the animation. Once
            // selection has been issued we only observe, never press again.
            guard let live = snapshot() else {
                if selected { continue }
                return nil
            }
            if selected, let target {
                if expected.arrived(at: target, in: live) { return target }
                guard live == expected else { return nil }
                continue
            }
            if added && target == nil {
                if live == initial { continue }
                guard let newSpace = initial.addition(in: live) else { return nil }
                target = newSpace
                expected = live
                continue
            }
            guard live == expected else { return nil }
            let button: Button
            if let target {
                guard let index = live.missionControlOrder.firstIndex(of: target) else { return nil }
                button = .desktop(index)
            } else { button = .add }
            switch press(button, live) {
            case .loading: continue
            case .cancelled: return nil
            case .issued:
                if target == nil { added = true } else { selected = true }
            }
        }
        return nil
    }
    /// Prepare without touring the user's desktops. A press is never
    /// retried, even when its reply times out. Re-select the original Space
    /// only to dismiss Mission Control after the last verified addition.
    func prepare(_ plan: WorkspacePreparation) async -> [NativeSpaceID]? {
        var expected = plan.baseline
        guard !Task.isCancelled, snapshot() == expected else { return nil }
        if plan.missing.isEmpty { return [] }
        guard open() else { return nil }
        var result: [NativeSpaceID] = []
        for index in plan.missing.indices {
            var issued = false
            for _ in 0..<45 {
                do { try await pause() } catch { return nil }
                guard !Task.isCancelled, let live = snapshot() else { return nil }
                if issued {
                    if live == expected { continue }
                    guard let added = expected.addition(in: live), live.order.last == added else { return nil }
                    result.append(added)
                    expected = live
                    issued = false
                    break
                }
                guard live == expected, live.canAdd else { return nil }
                switch press(.add, expected) {
                case .cancelled: return nil
                case .loading: continue
                case .issued: issued = true
                }
            }
            guard result.count == index + 1 else { return nil }
        }
        guard result.count == plan.missing.count, let index = expected.order.firstIndex(of: expected.current)
        else { return nil }
        for _ in 0..<20 {
            do { try await pause() } catch { return nil }
            guard !Task.isCancelled, snapshot() == expected else { return nil }
            switch press(.desktop(index), expected) {
            case .cancelled: return nil
            case .loading: continue
            case .issued: return result
            }
        }
        return nil
    }

}

extension WindowCoordinator {
    /// nil destination requests one new ordinary desktop. Only call this
    /// from an explicit desktop action. A nil result requires manual review.
    public func navigateDesktop(
        from origin: SavedLayoutDesktop, to destination: NativeSpaceID?,
        allowed: @escaping @MainActor () -> Bool
    ) async -> NativeSpaceID? {
        let operation = navigationOperation(on: origin.displayID, allowed: allowed)
        return await operation?.run(from: origin.spaceID, destination: destination)
    }

    /// Check elapsed idle time only. No keys, events or pointer locations are recorded.
    public static func noWorkspaceInput(since started: TimeInterval) -> Bool {
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        return !IsSecureEventInputEnabled() && [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
            .allSatisfy { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) > elapsed }
    }

    public func prepareDesktops(
        _ plan: WorkspacePreparation, allowed: @escaping @MainActor () -> Bool
    ) async -> [NativeSpaceID]? {
        let started = ProcessInfo.processInfo.systemUptime
        let operation = navigationOperation(on: plan.baseline.display) {
            allowed() && Self.noWorkspaceInput(since: started)
        }
        return await operation?.prepare(plan)
    }

    private func navigationOperation(
        on displayID: DisplayID, allowed: @escaping @MainActor () -> Bool
    ) -> MissionControlNavigation? {
        guard let system = system as? AccessibilityWindowSystem,
              let display = system.displays().first(where: { $0.id == displayID }),
              let controls = MissionControlControls(frame: display.frame) else { return nil }
        func read() -> DesktopNavigation? {
            guard AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return nil }
            let displays = system.displays()
            guard displays.contains(where: { $0.id == display.id && $0.frame == display.frame
                && $0.persistentIdentifier == display.persistentIdentifier }),
                let topology = system.navigationTopology(displays: displays) else { return nil }
            return DesktopNavigation(topology, display: display.id)
        }
        guard allowed() else { return nil }
        return MissionControlNavigation(snapshot: read, open: { allowed() && controls.open() }) { button, expected in
            guard allowed() else { return .cancelled }
            guard let element = controls.button(button, count: expected.missionControlOrder.count) else { return .loading }
            guard read() == expected, !Task.isCancelled, allowed() else { return .cancelled }
            // Even a messaging timeout counts as an attempt.
            _ = AXUIElementPerformAction(element, kAXPressAction as CFString)
            return .issued
        }
    }
}

/// The Accessibility hierarchy is a system UI detail, not a stable API.
/// Match the full display frame and inspect only roles, identifiers and
/// button state. Never use a screen coordinate or a localized title to click.
@MainActor
private struct MissionControlControls {
    let frame: BTRect
    private let owners: [(process: NSRunningApplication, application: AXUIElement)]

    init?(frame: BTRect) {
        // Both the owner and the position of mc.display in its tree can
        // change independently of the macOS version. Inspect only Apple's
        // two system processes and require one matching display.
        owners = ["com.apple.WindowManager", "com.apple.dock"].compactMap { bundle in
            let matches = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
            guard matches.count == 1, let owner = matches.first, !owner.isTerminated,
                  owner.bundleURL?.standardizedFileURL.path.hasPrefix("/System/Library/CoreServices/") == true
            else { return nil }
            return (owner, AXUIElementCreateApplication(owner.processIdentifier))
        }
        guard !owners.isEmpty else { return nil }
        self.frame = frame
    }

    private var roots: [[AXUIElement]] {
        owners.compactMap { $0.process.isTerminated ? nil : children($0.application) }
    }

    func open() -> Bool {
        let current = roots
        guard !current.isEmpty, !current.joined().contains(where: { ["mc", "mc.display"].contains(identifier($0)) })
        else { return false }
        return NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app"))
    }

    func button(_ button: MissionControlNavigation.Button, count: Int) -> AXUIElement? {
        let displays = roots.flatMap { root -> [AXUIElement] in
            if let group = single(root, id: "mc", role: kAXGroupRole) { return children(group) ?? [] }
            return root
        }
        let matches = displays.filter {
            identifier($0) == "mc.display" && role($0) == kAXGroupRole && matchesFrame($0)
        }
        guard matches.count == 1, let group = matches.first, let groups = children(group),
              let bar = single(groups, id: "mc.spaces", role: kAXGroupRole),
              let controls = children(bar),
              let list = single(controls, id: "mc.spaces.list", role: kAXListRole),
              let desktops = children(list), desktops.count == count,
              desktops.allSatisfy({ role($0) == kAXButtonRole }) else { return nil }
        let result: AXUIElement
        switch button {
        case .add:
            guard let add = single(controls, id: "mc.spaces.add", role: kAXButtonRole) else { return nil }
            result = add
        case .desktop(let index):
            guard desktops.indices.contains(index) else { return nil }
            result = desktops[index]
        }
        var actions: CFArray?
        guard attribute(result, kAXEnabledAttribute) as? Bool == true,
              AXUIElementCopyActionNames(result, &actions) == .success,
              (actions as? [String])?.contains(kAXPressAction) == true else { return nil }
        return result
    }

    private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(element, 0.05) == .success,
              AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private func children(_ e: AXUIElement) -> [AXUIElement]? {
        guard let items = attribute(e, kAXChildrenAttribute) as? [AXUIElement], items.count <= 256 else { return nil }
        return items
    }

    private func identifier(_ e: AXUIElement) -> String { attribute(e, kAXIdentifierAttribute) as? String ?? "" }
    private func role(_ e: AXUIElement) -> String? { attribute(e, kAXRoleAttribute) as? String }

    private func single(_ items: [AXUIElement], id: String, role expected: String) -> AXUIElement? {
        let matches = items.filter { role($0) == expected && identifier($0) == id }
        return matches.count == 1 ? matches.first : nil
    }

    private func matchesFrame(_ e: AXUIElement) -> Bool {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let p = attribute(e, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attribute(e, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &point),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return false }
        return frame == BTRect(x: point.x, y: point.y, width: size.width, height: size.height)
    }
}
