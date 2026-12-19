// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI

/// Only the switcher borrows keyboard focus. Dock surfaces accept clicks while
/// the user continues typing in the active application.
@MainActor final class WorkspacePanels {
    private var switcher: WorkspacePanel?
    private var control: WorkspacePanel?
    private var drawer: WorkspacePanel?
    private var onDismiss: (() -> Void)?
    private var stopObserving: (() -> Void)?
    private let present: (NSPanel) -> Bool
    let switcherArea: (DisplayID?) -> NSRect?
    private let observeClicks: (@escaping @MainActor (NSPoint, TimeInterval) -> Void) -> () -> Void

    convenience init() {
        self.init(present: { panel in
            if panel.canBecomeKey {
                if !panel.isKeyWindow { panel.makeKeyAndOrderFront(nil) }
                return panel.isKeyWindow
            }
            if !panel.isVisible || !panel.isOnActiveSpace { panel.orderFrontRegardless() }
            return true
        }, switcherArea: { focused in
            let screens = NSScreen.screens.map { screen in
                let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
                    .map { DisplayID(rawValue: $0.stringValue) }
                return (id, screen.frame, screen.visibleFrame)
            }
            return Self.preferredArea(focused: focused, pointer: NSEvent.mouseLocation, screens: screens)
        }, observeClicks: Self.observeMouseDown)
    }

    /// NSScreen.main can still name the last BetterTile panel's display.
    /// The front window owns a keyboard gesture, even with a parked pointer.
    static func preferredArea(focused: DisplayID?, pointer: NSPoint,
                              screens: [(id: DisplayID?, frame: NSRect, visible: NSRect)]) -> NSRect? {
        let usable = screens.filter { !$0.visible.isEmpty }
        if let focused, let area = usable.first(where: { $0.id == focused }) { return area.visible }
        return usable.first(where: { $0.frame.contains(pointer) })?.visible ?? usable.first?.visible
    }

    init(present: @escaping (NSPanel) -> Bool, switcherArea: @escaping (DisplayID?) -> NSRect?,
         observeClicks: @escaping (@escaping @MainActor (NSPoint, TimeInterval) -> Void) -> () -> Void) {
        self.present = present
        self.switcherArea = switcherArea
        self.observeClicks = observeClicks
    }

    isolated deinit { hideAll() }

    func showSwitcher(content: AnyView, preferredSize: NSSize = .init(width: 440, height: 396),
                      in resolvedArea: NSRect? = nil,
                      heldModifier: NSEvent.ModifierFlags = [], onTakeover: (() -> Void)? = nil,
                      onCancel: @escaping () -> Void) {
        guard let area = resolvedArea ?? switcherArea(nil), !area.isEmpty else {
            hideSwitcher()
            onCancel()
            return
        }
        let panel = switcher ?? WorkspacePanel(keyboard: true)
        switcher = panel
        panel.onOptionRelease = nil
        panel.onTakeover = onTakeover
        panel.heldModifier = heldModifier
        panel.onCancel = { [weak self] in
            self?.hideSwitcher()
            onCancel()
        }
        // Keep the search field stationary as the number of matches changes.
        let size = NSSize(width: min(preferredSize.width, area.width), height: min(preferredSize.height, area.height))
        let frame = NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                           width: size.width, height: size.height)
        panel.update(frame: frame, content: content)
        let opening = !panel.isVisible
        if !present(panel) { panel.onCancel?() }
        else if opening { WorkspacePanelMotion.reveal(panel) }
    }

    var windowMenuAnchor: NSPoint {
        let pointer = NSEvent.mouseLocation
        guard let frame = (switcher ?? drawer)?.frame, !frame.contains(pointer) else { return pointer }
        return NSPoint(x: frame.maxX - 30, y: frame.maxY - 36)
    }

    func hideSwitcher() {
        let panel = switcher
        switcher = nil
        panel?.dismiss()
    }

    /// Option-click can close or minimize every window in an application.
    /// Keep the request scoped to this panel until Option is up. A different
    /// action, dismissal or loss of focus cancels it.
    func afterOptionRelease(flags: NSEvent.ModifierFlags = NSEvent.modifierFlags, _ action: @escaping () -> Void) {
        guard let switcher else { return }
        if flags.contains(.option) { switcher.onOptionRelease = action }
        else { action() }
    }

    func showControl(frame: NSRect, content: AnyView) {
        let panel = control ?? WorkspacePanel(keyboard: false)
        control = panel
        panel.hasShadow = false
        panel.update(frame: frame, content: content)
        _ = present(panel)
    }

    /// The owner tracks hover and dismisses previews when the pointer leaves.
    func showDrawer(frame: NSRect, content: AnyView) {
        stopWatchingDrawer()
        updateDrawer(frame: frame, content: content)
    }

    private func updateDrawer(frame: NSRect, content: AnyView) {
        let panel = drawer ?? WorkspacePanel(keyboard: false)
        drawer = panel
        let opening = !panel.isVisible
        panel.update(frame: frame, content: content)
        if present(panel), opening { WorkspacePanelMotion.reveal(panel) }
    }

    func showDrawer(frame: NSRect, content: AnyView, onDismiss: @escaping () -> Void) {
        updateDrawer(frame: frame, content: content)
        self.onDismiss = onDismiss
        guard stopObserving == nil else { return }
        let openedAt = ProcessInfo.processInfo.systemUptime
        stopObserving = observeClicks { [weak self, weak drawer] point, timestamp in
            // The control handles its own toggle. Dismissing on its mouse-down
            // would reopen the drawer on mouse-up.
            guard let self, let drawer, drawer === self.drawer, let onDismiss = self.onDismiss,
                  timestamp == 0 || timestamp >= openedAt,
                  !drawer.frame.contains(point), control?.frame.contains(point) != true else { return }
            hideDrawer()
            onDismiss()
        }
    }

    private func stopWatchingDrawer() {
        onDismiss = nil
        stopObserving?()
        stopObserving = nil
    }

    func hideDrawer() {
        stopWatchingDrawer()
        drawer?.dismiss()
        drawer = nil
    }

    func hideControl() {
        control?.dismiss()
        control = nil
    }

    func hideDock() {
        hideDrawer()
        hideControl()
    }

    func hideAll() {
        hideSwitcher()
        hideDock()
    }

    private static func observeMouseDown(_ handle: @escaping @MainActor (NSPoint, TimeInterval) -> Void) -> () -> Void {
        let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let local = NSEvent.addLocalMonitorForEvents(matching: buttons) { event in
            MainActor.assumeIsolated {
                let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
                handle(point, event.timestamp)
            }
            return event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: buttons) { event in
            MainActor.assumeIsolated { handle(event.locationInWindow, event.timestamp) }
        }
        return {
            if let local { NSEvent.removeMonitor(local) }
            if let global { NSEvent.removeMonitor(global) }
        }
    }
}

@MainActor private final class WorkspacePanel: NSPanel, NSWindowDelegate {
    private let keyboard: Bool
    var onCancel: (() -> Void)?
    var onTakeover: (() -> Void)?
    var onOptionRelease: (() -> Void)?
    var heldModifier: NSEvent.ModifierFlags = []
    override var canBecomeKey: Bool { keyboard }
    override var canBecomeMain: Bool { false }

    init(keyboard: Bool) {
        self.keyboard = keyboard
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        if keyboard { delegate = self }
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = keyboard ? .popUpMenu : .statusBar
        collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = !keyboard
        isOpaque = false
        backgroundColor = .clear
        animationBehavior = .none
        hasShadow = true
    }

    required init?(coder: NSCoder) { nil }

    func update(frame: NSRect, content: AnyView) {
        if self.frame != frame { setFrame(frame, display: false) }
        if let host = contentView as? WorkspaceHostingView {
            host.rootView = content
        } else {
            let host = WorkspaceHostingView(rootView: content)
            host.sizingOptions = []
            host.frame = NSRect(origin: .zero, size: frame.size)
            contentView = host
        }
    }

    // Typing, a click or Find takes over before releasing the modifier can commit
    // a different row. No global keyboard monitor is needed.
    private func takeOverGesture() {
        let action = onTakeover
        onTakeover = nil
        action?()
    }

    /// The event tap passes text through untouched. Only this panel can
    /// interpret a key as typing while the original switch modifier is down.
    private func handleHeldKey(_ event: NSEvent) -> Bool {
        guard !heldModifier.isEmpty, event.modifierFlags.contains(heldModifier),
              let host = initialFirstResponder as? WindowSwitcherSearchHost,
              firstResponder === host || firstResponder === host.field.currentEditor() else { return false }
        let flags = event.modifierFlags.subtracting(heldModifier)
        guard flags.isDisjoint(with: [.control, .command, .option]) else { return false }
        if firstResponder === host, host.navigate(with: event) { return true }
        guard !flags.contains(.function), let text = event.characters(byApplyingModifiers: flags), !text.isEmpty,
              text.rangeOfCharacter(from: .controlCharacters) == nil,
              let typing = NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow, modifierFlags: flags,
                  timestamp: event.timestamp, windowNumber: windowNumber, context: nil, characters: text,
                  charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? text,
                  isARepeat: event.isARepeat, keyCode: event.keyCode),
              host.beginTyping(typing) else { return false }
        takeOverGesture()
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if keyboard, event.type == .keyDown, event.modifierFlags.contains(.command) {
            if handleHeldKey(event) { return true }
            // During Option-Tab, ask the current layout what Command alone
            // would produce. The unmodified character may use another script.
            let optionHeld = event.modifierFlags.contains(.option)
                && event.modifierFlags.isDisjoint(with: [.control, .shift])
                && (event.characters?.lowercased() == "f"
                    || event.characters(byApplyingModifiers: .command)?.lowercased() == "f")
            if FindShortcutCatcher.isFindShortcut(event) || optionHeld {
                let host = initialFirstResponder as? WindowSwitcherSearchHost
                if let field = host?.field ?? (initialFirstResponder as? PickerSearchField),
                   (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
                    takeOverGesture()
                    field.selectText(nil)
                    return true
                }
            } else if onTakeover != nil {
                // An unrelated command leaves the held picker without a
                // selection. Keep ordinary editing commands once searching.
                onCancel?()
                return false
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if keyboard {
            if let action = onOptionRelease {
                switch event.type {
                case .flagsChanged where !event.modifierFlags.contains(.option):
                    onOptionRelease = nil
                    action()
                    return
                case .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel:
                    onOptionRelease = nil
                default: break
                }
            }
            if event.type == .leftMouseDown {
                heldModifier = []
                takeOverGesture()
            } else if event.type == .flagsChanged || event.type == .keyDown {
                if !event.modifierFlags.contains(heldModifier) { heldModifier = [] }
                if event.type == .keyDown, handleHeldKey(event) { return }
            }
        }
        super.sendEvent(event)
    }

    func windowDidResignKey(_ notification: Notification) { onCancel?() }
    override func cancelOperation(_ sender: Any?) { onCancel?() }

    func dismiss() {
        heldModifier = []
        onTakeover = nil
        onOptionRelease = nil
        onCancel = nil
        if keyboard {
            endEditing(for: nil)
            makeFirstResponder(nil)
        }
        orderOut(nil)
        contentView = nil
    }
}

@MainActor private final class WorkspaceHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Animate only presentation. Selection, hit testing and dismissal are immediate.
@MainActor enum WorkspacePanelMotion {
    static func reveal(_ panel: NSPanel) {
        guard panel.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let screen = panel.screen, let layer = panel.contentView?.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.68
        fade.toValue = 1
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        fade.duration = 0.12
        fade.preferredFrameRateRange = range(maximum: screen.maximumFramesPerSecond)
        layer.add(fade, forKey: "BetterTileWorkspaceReveal")
    }

    static func range(maximum: Int) -> CAFrameRateRange {
        let rate = Float(maximum > 0 ? min(maximum, 120) : 60)
        return .init(minimum: min(60, rate), maximum: rate, preferred: rate)
    }
}
