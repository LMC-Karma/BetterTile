// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Carbon.HIToolbox

/// One request may cross several desktops. Only a verified key pair can
/// advance the idle-time boundary used by the next step and final focus.
public enum DesktopStepResult: Equatable {
    case unavailable
    case interrupted
    case posted(NativeSpaceID, DesktopStepReceipt)
}

/// Posting a pair does not establish delivery. Keep the original counters
/// until the desktop settles so a late pair never requires a second post.
public struct DesktopStepReceipt: Equatable, Sendable {
    let before: DesktopShortcut.Counts

    public enum Status: Equatable {
        case pending
        case confirmed(since: TimeInterval)
        case interrupted
    }

    func status(counts: DesktopShortcut.Counts, idle: Bool, ready: Bool, now: TimeInterval) -> Status {
        guard idle, counts.down &- before.down <= 1, counts.up &- before.up <= 1,
              counts.modifiers == before.modifiers else { return .interrupted }
        guard ready, counts.receivedOnePair(after: before) else { return .pending }
        return .confirmed(since: now)
    }
}

struct DesktopShortcut: Equatable {
    var code: UInt32
    var flags: UInt32

    struct Step: Equatable {
        let action: Int32
        let shortcut: DesktopShortcut
        let destination: NativeSpaceID
    }

    /// Accept only a known system combination. Ordinary typing, remaps to
    /// application commands and keys with unknown flags never reach Quartz.
    static func step(on route: DesktopRoute, from current: NativeSpaceID,
                     pointerDisplay: DisplayID?, read: (Int32) -> Self?) -> Step? {
        guard let next = route.next(after: current) else { return nil }
        if let number = route.systemNumber, let (action, binding) = numbered(number, read: read) {
            return Step(action: action, shortcut: binding, destination: route.destination)
        }
        guard route.origin.displayID == pointerDisplay else { return nil }
        // Stop at the closest desktop with a shortcut, but only when the
        // steps from there to the destination can follow.
        if let stop = route.stopover(from: current, hasShortcut: { numbered($0, read: read) != nil }),
           arrow(right: route.goesRight(from: stop.space), read: read) != nil,
           let (action, binding) = numbered(stop.number, read: read) {
            return Step(action: action, shortcut: binding, destination: stop.space)
        }
        guard let (action, binding) = arrow(right: route.goesRight(from: current), read: read) else { return nil }
        return Step(action: action, shortcut: binding, destination: next)
    }

    static let previousAction: Int32 = 79, nextAction: Int32 = 81

    /// The macOS shortcut for the next or the previous Space.
    private static func arrow(right: Bool, read: (Int32) -> Self?) -> (action: Int32, binding: Self)? {
        let action = right ? nextAction : previousAction
        guard let binding = read(action), binding.matches(standard(action)) else { return nil }
        return (action, binding)
    }

    static func canStep(read: (Int32) -> Self?) -> Bool {
        arrow(right: false, read: read) != nil && arrow(right: true, read: read) != nil
    }

    private static let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                                 kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0]

    /// "Switch to Desktop 1" to "Switch to Desktop 16". macOS has no more.
    static let numberedActions: ClosedRange<Int32> = 118...133

    /// The keys that macOS gives an action: Control with an arrow for the
    /// next Space, Control with 1 to 0 for the first ten desktops, then
    /// Control-Option with 1 to 6.
    static func standard(_ action: Int32) -> Self? {
        func keys(_ code: Int, _ flags: CGEventFlags) -> Self { .init(code: UInt32(code), flags: UInt32(flags.rawValue)) }
        switch action {
        case previousAction: return keys(kVK_LeftArrow, [.maskControl, .maskSecondaryFn])
        case nextAction: return keys(kVK_RightArrow, [.maskControl, .maskSecondaryFn])
        case numberedActions:
            let index = Int(action - numberedActions.lowerBound)
            return keys(digits[index % digits.count], index < digits.count ? .maskControl : [.maskControl, .maskAlternate])
        default: return nil
        }
    }

    /// The macOS shortcut "Switch to Desktop N", when it is on and still has
    /// its standard keys.
    private static func numbered(_ number: Int, read: (Int32) -> Self?) -> (action: Int32, binding: Self)? {
        guard (1...numberedActions.count).contains(number) else { return nil }
        let action = numberedActions.lowerBound + Int32(number - 1)
        guard let binding = read(action), binding.matches(standard(action)) else { return nil }
        return (action, binding)
    }

    static func missing(upTo count: Int, read: (Int32) -> Self?) -> [Int] {
        guard count > 0 else { return [] }
        return (1...min(count, numberedActions.count)).filter { numbered($0, read: read) == nil }
    }

    /// An arrow key adds the function and numeric-pad bits by itself.
    func matches(_ other: Self?) -> Bool {
        func modifiers(_ flags: UInt32) -> CGEventFlags {
            CGEventFlags(rawValue: UInt64(flags)).subtracting([.maskNumericPad, .maskSecondaryFn])
        }
        return code == other?.code && modifiers(flags) == other.map { modifiers($0.flags) }
    }

    var eventFlags: CGEventFlags {
        // macOS adds the numeric-pad bit for arrows. Only carry function,
        // Control and Option from the verified shortcut into the key-down event.
        CGEventFlags(rawValue: UInt64(flags)).intersection([.maskControl, .maskAlternate, .maskSecondaryFn])
    }

    struct Counts: Equatable, Sendable {
        let down: UInt32
        let up: UInt32
        let modifiers: UInt32
        func receivedOnePair(after before: Self) -> Bool {
            down &- before.down == 1 && up &- before.up == 1 && modifiers == before.modifiers
        }

        static func current() -> Self {
            .init(down: CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown),
                  up: CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyUp),
                  modifiers: CGEventSource.counterForEventType(.combinedSessionState, eventType: .flagsChanged))
        }
    }
}

/// One reading of the macOS desktop shortcuts. It changes none of them.
///
/// The keyboard preferences name the action that a shortcut belongs to. The
/// list of system shortcuts tells which keys are on, without the action, and
/// other actions can use the same keys. So the preference decides, and the
/// list can only rule a key out. Neither knows when the app in front has
/// turned the system shortcuts off for itself.
struct DesktopShortcutReading {
    /// `AppleSymbolicHotKeys` in the keyboard preferences, by action number.
    let stored: [String: Any]
    let active: [DesktopShortcut]

    static func current() -> Self? {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let keys = list?.takeRetainedValue() as? [[String: Any]] else { return nil }
        let preferences = UserDefaults(suiteName: "com.apple.symbolichotkeys")
        return .init(stored: preferences?.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:], active: keys.compactMap(shortcut))
    }

    /// The list has Carbon modifiers. It gives arrow keys the function bit.
    static func shortcut(_ entry: [String: Any]) -> DesktopShortcut? {
        guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true,
              let code = entry[kHISymbolicHotKeyCode as String] as? Int, (0..<128).contains(code),
              let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int else { return nil }
        let known: [(Int, CGEventFlags)] = [
            (cmdKey, .maskCommand), (shiftKey, .maskShift), (optionKey, .maskAlternate),
            (controlKey, .maskControl), (Int(kEventKeyModifierFnMask), .maskSecondaryFn)
        ]
        guard modifiers & ~known.reduce(0, { $0 | $1.0 }) == 0 else { return nil }
        let flags = known.reduce(into: CGEventFlags()) { if modifiers & $1.0 != 0 { $0.insert($1.1) } }
        return .init(code: UInt32(code), flags: UInt32(flags.rawValue))
    }

    func read(_ action: Int32) -> DesktopShortcut? {
        guard let shortcut = assigned(action), active.contains(where: shortcut.matches) else { return nil }
        return shortcut
    }

    private func assigned(_ action: Int32) -> DesktopShortcut? {
        guard let entry = stored[String(action)] as? [String: Any] else {
            // Without an entry, macOS has the arrows on and the numbers off.
            return stored[String(action)] == nil && !DesktopShortcut.numberedActions.contains(action)
                ? DesktopShortcut.standard(action) : nil
        }
        guard entry["enabled"] as? Bool == true else { return nil }
        guard let value = entry["value"] else { return DesktopShortcut.standard(action) }
        guard let keys = (value as? [String: Any])?["parameters"] as? [Int], keys.count == 3,
              let code = UInt32(exactly: keys[1]), code < 128, let flags = UInt32(exactly: keys[2]) else { return nil }
        return .init(code: code, flags: flags)
    }
}

/// "When switching to an application, switch to a Space with open windows for
/// the application", in System Settings. It writes the first key. The Dock
/// also reads the second, older one. An absent value means on.
///
/// "Automatically rearrange Spaces based on most recent use" is on by default
/// too. The app's desktop can then move next to the current one, and the trip
/// no longer ends in the order that it was planned for. Only a clear "off" counts.
enum DesktopFollowsApplication {
    static func isOn(global: UserDefaults, dock: UserDefaults?) -> Bool {
        func on(_ defaults: UserDefaults?, _ key: String) -> Bool {
            defaults?.object(forKey: key) == nil || defaults?.bool(forKey: key) == true
        }
        return on(global, "AppleSpacesSwitchOnActivate") && on(dock, "workspaces-auto-swoosh")
    }

    static func inFixedOrder(global: UserDefaults, dock: UserDefaults?) -> Bool {
        isOn(global: global, dock: dock) && dock?.object(forKey: "mru-spaces") as? Bool == false
    }
}

extension WindowCoordinator {
    private static var dockPreferences: UserDefaults? { UserDefaults(suiteName: "com.apple.dock") }

    /// A simulated window system has no shortcuts and reads no preferences.
    private var isLive: Bool { system is AccessibilityWindowSystem }

    /// Whether macOS shows the desktop of an app that comes to the front.
    /// Without it, an activation only takes the focus from the user's window.
    public var desktopFollowsApplications: Bool {
        !isLive || DesktopFollowsApplication.isOn(global: .standard, dock: Self.dockPreferences)
    }

    /// The shortcuts would show the desktops between, and macOS lets an app
    /// bring its own desktop in one move.
    public func passesDesktops(on route: DesktopRoute) -> Bool {
        guard isLive, route.stops.count > 2,
              DesktopFollowsApplication.inFixedOrder(global: .standard, dock: Self.dockPreferences),
              let step = enabledStep(on: route, from: route.origin.spaceID) else { return false }
        return step.destination != route.destination
    }

    /// The desktops up to `count` without a shortcut of macOS that BetterTile
    /// can press.
    public func missingDesktopShortcuts(upTo count: Int) -> [Int] {
        guard isLive, let reading = DesktopShortcutReading.current() else { return [] }
        return DesktopShortcut.missing(upTo: count, read: reading.read)
    }

    /// Whether macOS has its shortcuts for the next and the previous Space on.
    public var desktopStepsAreOn: Bool {
        guard isLive else { return true }
        guard let reading = DesktopShortcutReading.current() else { return false }
        return DesktopShortcut.canStep(read: reading.read)
    }

    /// Whether a shortcut can start this trip now. It presses nothing.
    public func canStep(on route: DesktopRoute) -> Bool {
        isLive && enabledStep(on: route, from: route.origin.spaceID) != nil
    }

    /// Send one verified step at most. An interrupted press must never be
    /// retried. The caller must prove actual arrival before requesting more.
    public func requestDesktopStep(on route: DesktopRoute, from current: NativeSpaceID,
                                   since started: TimeInterval,
                                   allowed: () -> Bool) async -> DesktopStepResult {
        guard let adapter = system as? AccessibilityWindowSystem,
              let planned = enabledStep(on: route, from: current) else { return .unavailable }
        // A click while Command-Tab is held can precede the modifier release.
        for _ in 0..<20 where !Self.canPostDesktopStep {
            guard !Task.isCancelled, Self.noWorkspaceInput(since: started), allowed() else { return .interrupted }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return .interrupted }
        }
        guard let live = adapter.navigationTopology(displays: adapter.displays()),
              route.agrees(with: live, at: current), !Task.isCancelled, allowed(),
              enabledStep(on: route, from: current) == planned,
              let receipt = Self.post(planned.shortcut, since: started) else { return .interrupted }
        return .posted(planned.destination, receipt)
    }

    public static func desktopStepStatus(_ receipt: DesktopStepReceipt, since started: TimeInterval)
        -> DesktopStepReceipt.Status {
        guard !Task.isCancelled, AXIsProcessTrusted(), CGPreflightPostEventAccess(),
              !IsSecureEventInputEnabled() else { return .interrupted }
        let now = ProcessInfo.processInfo.systemUptime
        let idle = [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel].allSatisfy {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) > now - started
        }
        return receipt.status(counts: .current(), idle: idle, ready: canPostDesktopStep, now: now)
    }

    private func enabledStep(on route: DesktopRoute, from current: NativeSpaceID) -> DesktopShortcut.Step? {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), let reading = DesktopShortcutReading.current() else { return nil }
        let pointer = NSScreen.screens.first.flatMap {
            Self.pointerDisplay(at: NSEvent.mouseLocation, mainScreenFrame: $0.frame, in: system.displays())
        }
        return DesktopShortcut.step(on: route, from: current, pointerDisplay: pointer, read: reading.read)
    }

    /// The display that macOS switches. AppKit gives a pointer in the top row
    /// the y of the upper edge, which no frame of `NSScreen` contains.
    static func pointerDisplay(at mouse: CGPoint, mainScreenFrame: CGRect, in displays: [DisplaySnapshot]) -> DisplayID? {
        PointerDisplay.display(at: CoordinateConverter.pointToTopLeft(mouse, mainScreenFrame: mainScreenFrame), in: displays)?.id
    }

    /// Only quiet input permits a visit. Save can still read windows when
    /// the only obstacle is a modifier that the keyboard keeps reporting.
    public enum WorkspaceInput: Sendable { case quiet, modifier, busy }

    public static func workspaceInput(since started: TimeInterval) -> WorkspaceInput {
        noWorkspaceInput(since: started) ? desktopStepInput : .busy
    }

    static var canPostDesktopStep: Bool { desktopStepInput == .quiet }

    private static var desktopStepInput: WorkspaceInput {
        guard NSEvent.pressedMouseButtons == 0, !IsSecureEventInputEnabled() else { return .busy }
        return modifierInput(keyboard: CGEventSource.flagsState(.hidSystemState), session: CGEventSource.flagsState(.combinedSessionState),
                             lastChange: CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .flagsChanged))
    }

    nonisolated static func modifierInput(keyboard: CGEventFlags, session: CGEventFlags, lastChange: TimeInterval) -> WorkspaceInput {
        if noModifierIsHeld(keyboard: keyboard, session: session, lastChange: lastChange) { return .quiet }
        // A recent change can be the start of a shortcut. After a second,
        // only a hardware flag can still be blocking the step.
        return lastChange.isFinite && lastChange > 1 ? .modifier : .busy
    }

    /// Another app can post a modifier and never release it. macOS then reports it for the session until the next key,
    /// although no key is down. After a second without a change it is not part of a shortcut.
    nonisolated static func noModifierIsHeld(keyboard: CGEventFlags, session: CGEventFlags, lastChange: TimeInterval) -> Bool {
        let modifiers: CGEventFlags = [.maskControl, .maskShift, .maskAlternate, .maskCommand, .maskSecondaryFn]
        return keyboard.isDisjoint(with: modifiers) && (session.isDisjoint(with: modifiers) || lastChange > 1)
    }

    /// Press and release the keys once. Nothing else posts a key event.
    private static func post(_ shortcut: DesktopShortcut, since started: TimeInterval) -> DesktopStepReceipt? {
        guard canPostDesktopStep else { return nil }
        let before = DesktopShortcut.Counts.current()
        guard noWorkspaceInput(since: started), press(shortcut) else { return nil }
        return DesktopStepReceipt(before: before)
    }

    static func press(_ shortcut: DesktopShortcut) -> Bool {
        let code = CGKeyCode(shortcut.code)
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { return false }
        let flags = CGEventSource.flagsState(.hidSystemState).intersection(.maskAlphaShift)
        down.flags = shortcut.eventFlags.union(flags)
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}
