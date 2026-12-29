// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Carbon.HIToolbox

/// The app that had the keyboard, and the desktops that showed then.
struct KeyboardOwner {
    let application: NSRunningApplication
    let desktops: [DisplayID: NativeSpaceID]
}

extension WindowCoordinator {
    /// Makes BetterTile the active app when a password field has the keyboard, so that the
    /// field lets go of it. A desktop can show a sign-in page or a terminal with Secure
    /// Keyboard Entry, and BetterTile presses no shortcut while Secure Input is on.
    ///
    /// It does nothing while somebody uses the Mac. macOS counts keys and clicks also
    /// during Secure Input. BetterTile reads only the time of the last one. It leaves a
    /// prompt of macOS or of a menu bar app alone, because that waits for the user.
    ///
    /// - Parameter start: When the wait began. After input since then, somebody can be
    ///   about to type the password, so the Mac must be quiet for longer.
    /// - Returns: Whether Secure Input is off now.
    public func takeKeyboardFromPasswordField(waitingSince start: TimeInterval) async -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard let adapter = system as? AccessibilityWindowSystem, IsSecureEventInputEnabled(),
              Self.noInput(since: now - (Self.noInput(since: start) ? 2 : 10)), NSEvent.pressedMouseButtons == 0,
              let owner = NSWorkspace.shared.frontmostApplication, owner != .current, owner.activationPolicy == .regular else { return false }
        // With a key window on this desktop, macOS does not go to another one where BetterTile has a window.
        let panel = FocusPanel()
        panel.orderFrontRegardless()
        panel.makeKey()
        NSApp.activate(ignoringOtherApps: true)
        for _ in 0..<25 where IsSecureEventInputEnabled() { await WindowCarry.rest(.milliseconds(20)) }
        panel.orderOut(nil)
        if let desktops = adapter.refreshNativeDesktopObservation()?.currentSpaceByDisplay {
            keyboardOwners.append(.init(application: owner, desktops: desktops))
        }
        return !IsSecureEventInputEnabled()
    }

    /// Gives the keyboard back when the same desktops still show and nothing else took it.
    public func returnKeyboard() {
        guard !keyboardOwners.isEmpty else { return }
        defer { keyboardOwners = [] }
        guard let adapter = system as? AccessibilityWindowSystem, NSApp.isActive, NSApp.keyWindow == nil,
              let desktops = adapter.refreshNativeDesktopObservation()?.currentSpaceByDisplay,
              let owner = keyboardOwners.last(where: { $0.desktops == desktops }), !owner.application.isTerminated else { return }
        owner.application.activate()
    }
}

/// An invisible window that can have the keyboard on every desktop.
private final class FocusPanel: OverlayPanel {
    override var canBecomeKey: Bool { true }

    init() {
        super.init(frame: .init(x: NSEvent.mouseLocation.x, y: NSEvent.mouseLocation.y, width: 1, height: 1), defer: false)
        alphaValue = 0
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }
}
