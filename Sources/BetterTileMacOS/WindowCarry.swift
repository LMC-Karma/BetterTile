// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Carbon.HIToolbox

/// Moves one window to another desktop the way a person does it: hold the
/// title bar, press the macOS desktop shortcut, let go. macOS has no public
/// call that moves the window of another app between desktops.
@MainActor struct WindowCarry {
    enum Outcome: Equatable {
        case arrived
        /// The window or its desktop did not follow. Nothing is held any more.
        case refused
        /// The user clicked or typed. Nothing is held any more.
        case interrupted
    }

    /// Marks the mouse events of a carry, so that BetterTile's own drag
    /// features do not take them for the user's.
    nonisolated static let mark: Int64 = 0x4254_4361_7272_79

    /// Points that move the window, the best one first.
    var handles: () -> [BTPoint]
    /// Whether the window is in front at this point.
    var isInFront: (BTPoint) -> Bool
    /// Where macOS shows the window now. Nil when unknown.
    var place: () -> BTPoint?
    var pointer: () -> BTPoint
    var send: (CGEventType, BTPoint) -> Void
    /// Presses one desktop shortcut. Returns the desktop that it leads to.
    var step: (NativeSpaceID) -> NativeSpaceID?
    var current: () -> NativeSpaceID?
    /// Whether every click and key since the start came from this carry.
    var isUndisturbed: () -> Bool
    /// Holds back every other mouse press. Nothing may be held without it.
    var block: () -> Bool
    /// Lets them through again, after a press that was held back has ended.
    var unblock: () async -> Void
    var pause: (Duration) async -> Void = rest
    var setupProgress: ResultPillController?

    /// Waits also after the command was cancelled. A window that is let go too
    /// fast stays held for macOS, and then every later command waits for a
    /// button that nobody presses.
    static func rest(_ duration: Duration) async {
        await Task { try? await Task.sleep(for: duration) }.value
    }

    func run(from origin: NativeSpaceID, to destination: NativeSpaceID) async -> Outcome {
        let home = pointer()
        // Until the shield is on, the setup cover must catch clicks. We
        // can look for title bar handles, but cannot hit-test through it.
        let covered = setupProgress?.coversDesktop == true
        let candidates = await grips(behindCover: covered)
        guard !candidates.isEmpty else { return isUndisturbed() ? .refused : .interrupted }
        guard block() else { return .refused }
        setupProgress?.setCarryShielded(true)
        let checked = covered ? await grips() : candidates
        let result: Outcome
        if checked.isEmpty {
            result = isUndisturbed() ? .refused : .interrupted
        } else {
            result = await drag(from: origin, to: destination, startingAt: checked, home: home)
        }
        setupProgress?.setCarryShielded(false)
        await unblock()
        return result
    }

    private func drag(from origin: NativeSpaceID, to destination: NativeSpaceID,
                      startingAt candidates: [BTPoint], home: BTPoint) async -> Outcome {
        var grips = candidates
        var outcome = Outcome.refused
        for attempt in 0..<3 {
            // Two presses in a row would count as a double-click on the title bar.
            if attempt > 0 {
                await pause(.milliseconds(600))
                // A busy app can leave out a part of its title bar the first time.
                let points = handles().filter(isInFront)
                if !points.isEmpty { grips = points }
            }
            // An app with its own title bar can take the first point for itself.
            let grip = grips[attempt % grips.count]
            send(.mouseMoved, grip)
            await pause(.milliseconds(60))
            guard isUndisturbed() else { break }
            // Without a place nobody can tell whether the window follows the pointer.
            var known = place()
            for _ in 0..<4 where known == nil { await pause(.milliseconds(25)); known = place() }
            guard let before = known else { continue }
            guard current() == origin, isUndisturbed() else { break }
            // The window can have moved. The same point can then be on one of its buttons.
            guard handles().contains(grip), isInFront(grip) else { continue }
            // From here on, every way out passes the release below.
            send(.leftMouseDown, grip)
            await pause(.milliseconds(60))
            let held = await holds(grip, before: before)
            if held { outcome = await travel(holding: grip, from: origin, to: destination) }
            send(.leftMouseUp, await putBack(grip, before: before))
            if held { break }
        }
        // macOS can report the button for a moment after the release. That is no click of the user.
        for _ in 0..<10 where !isUndisturbed() { await pause(.milliseconds(20)) }
        if outcome == .refused, !isUndisturbed() { outcome = .interrupted }
        send(.mouseMoved, home)
        return outcome
    }

    /// A press alone is a click. Small moves make it a drag. Sometimes macOS
    /// does not take the first press as one, and then only the desktop would change.
    /// macOS keeps a window at the edges of the display and of other windows for about
    /// 40 points, and lets no slanted drag through there. The way down is mostly free.
    /// The long moves are for a window that already lies at the bottom.
    private func holds(_ grip: BTPoint, before: BTPoint) async -> Bool {
        for step in [4.0, 8, 12, 24, 36, 48, 60] {
            guard isUndisturbed() else { return false }
            send(.leftMouseDragged, .init(x: grip.x, y: grip.y + step))
            for _ in 0..<4 {
                await pause(.milliseconds(25))
                if let now = place(), now != before { return true }
            }
        }
        return false
    }

    /// Moves the window back to its place. The start of a drag and the edges take a part of the way,
    /// so the second move makes up for what is left.
    /// - Returns: Where the pointer holds it now.
    private func putBack(_ grip: BTPoint, before: BTPoint) async -> BTPoint {
        var point = grip
        for isLast in [false, true] {
            send(.leftMouseDragged, point)
            for _ in 0..<5 {
                await pause(.milliseconds(20))
                if place() == before { return point }
            }
            guard !isLast, let now = place() else { break }
            point = .init(x: point.x + before.x - now.x, y: point.y + before.y - now.y)
        }
        return point
    }

    private func grips(behindCover: Bool = false) async -> [BTPoint] {
        // The window can still be on its way to the front.
        for _ in 0..<16 {
            guard isUndisturbed() else { return [] }
            let points = behindCover ? handles() : handles().filter(isInFront)
            if !points.isEmpty { return points }
            await pause(.milliseconds(25))
        }
        return []
    }

    private func travel(holding grip: BTPoint, from origin: NativeSpaceID, to destination: NativeSpaceID) async -> Outcome {
        send(.leftMouseDragged, .init(x: grip.x, y: grip.y + 1))
        await pause(.milliseconds(60))
        var here = origin
        while here != destination {
            guard isUndisturbed() else { return .interrupted }
            guard current() == here, let next = step(here) else { return .refused }
            // macOS shows the next desktop after about half a second.
            for _ in 0..<100 where current().map({ $0 == here }) != false { await pause(.milliseconds(15)) }
            guard current() == next else { return isUndisturbed() ? .refused : .interrupted }
            here = next
            await pause(.milliseconds(80))
        }
        guard isUndisturbed() else { return .interrupted }
        return current() == destination ? .arrived : .refused
    }

    /// The gaps between the title bar buttons, then the strip above them.
    /// Apps can fill the rest of a title bar with tabs or their own buttons.
    /// A gap with room for a button can hide one that the app did not name.
    nonisolated static func handles(window: BTRect, buttons: [BTRect]) -> [BTPoint] {
        let row = buttons.sorted { $0.minX < $1.minX }
        let gaps = zip(row, row.dropFirst()).compactMap { left, right -> BTPoint? in
            let gap = right.minX - left.maxX
            guard gap >= 3, gap < min(left.size.width, right.size.width) else { return nil }
            return .init(x: left.maxX + gap / 2, y: right.midY)
        }
        let above = row.compactMap { button in
            button.minY - window.minY >= 4 ? BTPoint(x: button.midX, y: (window.minY + button.minY) / 2) : nil
        }
        return (gaps.reversed() + above.reversed()).filter(window.contains)
    }
}

public enum WindowCarryResult: Equatable, Sendable {
    /// Input after `since` comes from the user.
    case arrived(since: TimeInterval)
    case refused(since: TimeInterval)
    case interrupted
}

/// Sends the mouse events of a carry and compares the clicks and keys of the
/// session with its own.
@MainActor private final class CarryInput {
    private let before = Reading.now()
    private var clicks: UInt32 = 0, keys: UInt32 = 0

    private struct Reading {
        let clicks, otherClicks, keys: UInt32
        static func now() -> Self {
            func count(_ type: CGEventType) -> UInt32 { CGEventSource.counterForEventType(.combinedSessionState, eventType: type) }
            return .init(clicks: count(.leftMouseDown), otherClicks: count(.rightMouseDown) &+ count(.otherMouseDown),
                         keys: count(.keyDown))
        }
    }

    /// Where the carry holds the button.
    private var holding: CGPoint?
    var isHolding: Bool { holding != nil }

    /// - Parameter point: Nil releases the button only if this carry holds it.
    func send(_ type: CGEventType, at point: CGPoint?) {
        guard let point = point ?? holding,
              let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { return }
        event.setIntegerValueField(.eventSourceUserData, value: WindowCarry.mark)
        // The user can hold Shift or Caps Lock. A plain drag needs no modifier.
        event.flags = []
        if type == .leftMouseDown { clicks += 1; holding = point }
        event.post(tap: .cghidEventTap)
        if type == .leftMouseUp { holding = nil }
    }
    /// The session can still see a button that no mouse holds.
    func releaseIfStuck() {
        guard CGEventSource.buttonState(.combinedSessionState, button: .left),
              !CGEventSource.buttonState(.hidSystemState, button: .left), let here = CGEvent(source: nil)?.location else { return }
        send(.leftMouseUp, at: here)
    }

    func willPressKey() { keys += 1 }
    /// macOS can count an event a moment after it was sent.
    var isUndisturbed: Bool {
        let now = Reading.now()
        return now.clicks &- before.clicks <= clicks && now.otherClicks == before.otherClicks && now.keys &- before.keys <= keys
    }
}

extension WindowCoordinator {
    /// Moves a window to another desktop of its display and follows it there.
    /// It uses public events and the desktop shortcuts of macOS, and stops
    /// when the user clicks or types.
    ///
    /// - Parameter otherShortcuts: The first try of a trip did not work. It goes desktop by desktop,
    ///   or straight to the desktop when a full-screen app is on the way. Use the other one.
    /// - Parameter stepping: Gets each desktop that a key leaves, and the one that macOS shows next.
    public func carryWindow(_ id: WindowID, on route: DesktopRoute, since started: TimeInterval, otherShortcuts: Bool = false,
                            setupProgress: ResultPillController? = nil,
                            stepping: @escaping (NativeSpaceID, NativeSpaceID) -> Void = { _, _ in },
                            allowed: @escaping () -> Bool) async -> WindowCarryResult {
        guard let adapter = system as? AccessibilityWindowSystem, AXIsProcessTrusted(), CGPreflightPostEventAccess(),
              let main = NSScreen.screens.first?.frame else { return .refused(since: started) }
        let display = route.origin.displayID, singleSteps = route.crossesFullScreen == otherShortcuts
        func nextStep(from space: NativeSpaceID) -> DesktopShortcut.Step? {
            guard let reading = DesktopShortcutReading.current() else { return nil }
            // The pointer holds the window, so it is on this display.
            return DesktopShortcut.step(on: route, from: space, pointerDisplay: display) {
                singleSteps && DesktopShortcut.numberedActions.contains($0) ? nil : reading.read($0)
            }
        }
        guard nextStep(from: route.origin.spaceID) != nil else { return .refused(since: started) }
        guard Self.canPostDesktopStep, Self.noWorkspaceInput(since: started), allowed() else { return .interrupted }
        guard case .applied = focusWindow(id) else { return .refused(since: started) }

        let input = CarryInput(), shield = WindowCarryShield()
        // Quit can come at any time. Never leave the button down.
        let quit = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { input.send(.leftMouseUp, at: nil) }
        }
        defer { NotificationCenter.default.removeObserver(quit) }
        let carry = WindowCarry(
            handles: { adapter.titleBarHandles(of: id) },
            isInFront: { (try? adapter.window(at: $0))??.id == id },
            place: { adapter.windowServerFrames(for: [id])?[id].map { .init(x: $0.minX, y: $0.minY) } },
            pointer: { CoordinateConverter.pointToTopLeft(NSEvent.mouseLocation, mainScreenFrame: main) },
            send: { input.send($0, at: CGPoint(x: $1.x, y: $1.y)) },
            step: { space in
                guard !IsSecureEventInputEnabled(), let next = nextStep(from: space) else { return nil }
                input.willPressKey()
                guard Self.press(next.shortcut) else { return nil }
                stepping(space, next.destination)
                return next.destination
            },
            current: {
                guard let live = adapter.navigationTopology(displays: adapter.displays()),
                      let here = live.currentSpace(on: display), route.agrees(with: live, at: here) else { return nil }
                return here
            },
            isUndisturbed: {
                !Task.isCancelled && allowed() && input.isUndisturbed && !shield.hasHeldBack
                    && (input.isHolding || Self.canPostDesktopStep
                        && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .scrollWheel) > ProcessInfo.processInfo.systemUptime - started)
            },
            block: { shield.start() },
            unblock: {
                for _ in 0..<50 where !shield.isReleased { await WindowCarry.rest(.milliseconds(20)) }
                shield.stop()
                await WindowCarry.rest(.milliseconds(40))
                input.releaseIfStuck()
            }, setupProgress: setupProgress
        )
        let outcome = await carry.run(from: route.origin.spaceID, to: route.destination)
        let since = ProcessInfo.processInfo.systemUptime
        switch outcome {
        case .interrupted: return .interrupted
        case .refused: return .refused(since: since)
        case .arrived:
            for _ in 0..<20 {
                if adapter.refreshNativeDesktopObservation()?.windowMembership[id] == [route.destination] { return .arrived(since: since) }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return .refused(since: since)
        }
    }
}

extension WindowCoordinator {
    /// Puts the pointer on a display and remembers where it was.
    public func keepPointer(in frame: BTRect) {
        guard let point = pointer, !frame.contains(point) else { return }
        let place = BTPoint(x: frame.midX.rounded(), y: frame.midY.rounded())
        pointerHome = (homeOfUntouchedPointer ?? point, place)
        CGWarpMouseCursorPosition(CGPoint(x: place.x, y: place.y))
    }

    public func returnPointer() {
        defer { pointerHome = nil }
        guard let home = homeOfUntouchedPointer else { return }
        CGWarpMouseCursorPosition(CGPoint(x: home.x, y: home.y))
    }

    private var pointer: BTPoint? {
        (NSScreen.screens.first?.frame).map { CoordinateConverter.pointToTopLeft(NSEvent.mouseLocation, mainScreenFrame: $0) }
    }

    /// Nil also after the user moved the pointer. Then it stays where the user put it.
    private var homeOfUntouchedPointer: BTPoint? {
        guard let (home, place) = pointerHome, let point = pointer, hypot(point.x - place.x, point.y - place.y) < 3 else { return nil }
        return home
    }
}

extension WindowCoordinator {
    /// Goes from a full-screen app to the desktop on its left. macOS keeps a
    /// full-screen app to the right of the desktop where it was opened.
    ///
    /// - Returns: Input after this time comes from the user. Nil when the full-screen app still shows.
    public func leaveFullScreen(on display: DisplayID, since started: TimeInterval, allowed: () -> Bool) async -> TimeInterval? {
        guard let adapter = system as? AccessibilityWindowSystem, AXIsProcessTrusted(), CGPreflightPostEventAccess() else { return nil }
        func space() -> (id: NativeSpaceID, isFullScreen: Bool)? {
            guard let live = adapter.refreshNativeDesktopObservation(), let id = live.currentSpace(on: display) else { return nil }
            return (id, live.fullscreenSpaceIDs.contains(id))
        }
        var since = started
        for press in 0...8 {
            guard let here = space() else { return nil }
            guard here.isFullScreen else { return since }
            guard press < 8 else { return nil }
            let action = DesktopShortcut.previousAction
            guard let shortcut = DesktopShortcutReading.current()?.read(action), shortcut.matches(DesktopShortcut.standard(action)),
                  allowed(), Self.canPostDesktopStep, Self.noWorkspaceInput(since: since), Self.press(shortcut) else { return nil }
            for _ in 0..<100 where space()?.id == here.id { try? await Task.sleep(for: .milliseconds(15)) }
            guard space()?.id != here.id else { return nil }
            since = ProcessInfo.processInfo.systemUptime
            try? await Task.sleep(for: .milliseconds(80))
        }
        return nil
    }
}
