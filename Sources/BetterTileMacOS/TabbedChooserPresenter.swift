// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore

/// A nonactivating panel that can give the keyboard back without closing first.
@MainActor public protocol KeyboardPanel: NSPanel {
    var keyboard: Bool { get set }
}

/// An independent, nonactivating chooser above Tabbed curtains and pane panels.
/// The owner forwards shared left clicks; temporary AppKit monitors cover own-window
/// clicks and global right clicks, which the shared left-button stream does not see.
@MainActor public final class TabbedChooserPresenter {
    public let panel: NSPanel
    public var onDismiss: (() -> Void)?
    public private(set) var isPresented = false
    private var dismissed = false
    private var presentedAt: TimeInterval = 0
    private let now: () -> TimeInterval
    private let contentSize: NSSize
    /// Open from the button and return to it, like a window preview.
    private let animates: Bool
    /// The panel takes keys when it opens. BetterTile stays in the background.
    private let takesKeyboard: Bool
    /// Free space above the content for a part that opens later.
    private let topReserve: CGFloat
    /// Whether the visible surface covers a screen point. A click elsewhere closes the chooser.
    private let covers: ((NSPoint) -> Bool)?
    private var anchorFrame = NSRect.zero
    private weak var previousKeyWindow: NSWindow?
    private var finish: (() -> Void)?

    /// Popups that only play their exit. They hold no role, focus or monitor.
    private static var leaving: [TabbedChooserPresenter] = []
    /// A Space change or a removed layout must not carry a fading popup along.
    static func finishLeaving() {
        for presenter in leaving { presenter.finishExit() }
    }

    private static let panelIdentifier = NSUserInterfaceItemIdentifier("BetterTileTabbedPopup")
    static func owns(_ window: NSWindow?) -> Bool { window?.identifier == panelIdentifier }
    private var localMouseDownMonitor: Any?
    private var globalRightMouseDownMonitor: Any?
    var addGlobalRightMouseMonitor: (@escaping @MainActor (NSPoint, TimeInterval) -> Void) -> Any? = { handler in
        NSEvent.addGlobalMonitorForEvents(matching: .rightMouseDown) { event in
            // Global AppKit events have screen coordinates and no owning window.
            let point = event.locationInWindow
            let timestamp = event.timestamp
            MainActor.assumeIsolated { handler(point, timestamp) }
        }
    }
    var removeMonitor: (Any) -> Void = { NSEvent.removeMonitor($0) }

    public convenience init(content: NSView, size: NSSize, appearance: OverlayAppearance = OverlayAppearance()) {
        self.init(content: content, size: size, appearance: appearance, panel: TabbedChooserPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false))
    }

    /// The panel already holds its content and surface. `size` is the body, without `topReserve`.
    /// `finish` releases the panel's content after the exit.
    public init(panel: NSPanel, size: NSSize, topReserve: CGFloat = 0, takesKeyboard: Bool = false, animates: Bool = true,
                covers: ((NSPoint) -> Bool)? = nil, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                finish: (() -> Void)? = nil) {
        self.panel = panel
        self.now = now
        self.animates = animates
        self.takesKeyboard = takesKeyboard
        self.topReserve = topReserve
        self.covers = covers
        self.finish = finish
        contentSize = size
        panel.identifier = Self.panelIdentifier
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isFloatingPanel = true
        // isFloatingPanel resets the level, so apply the chooser level afterward.
        panel.level = .modalPanel
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.animationBehavior = .none
        (panel as? TabbedChooserPanel)?.onCancel = { [weak self] in self?.dismiss() }
    }

    convenience init(content: NSView, size: NSSize, appearance: OverlayAppearance = OverlayAppearance(), panel: NSPanel, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.init(panel: panel, size: size, animates: false, now: now)
        panel.hasShadow = true
        let container = TabbedChooserContainer(frame: NSRect(origin: .zero, size: size))
        let radius = PopupGlass.panelRadius
        let backing = OverlayGlassView(frame: container.bounds)
        backing.cornerRadius = radius
        backing.isPopup = true
        backing.overlayAppearance = appearance
        backing.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.layer?.cornerRadius = radius
        container.layer?.masksToBounds = true
        content.frame = container.bounds
        content.autoresizingMask = [.width, .height]
        container.addSubview(backing)
        backing.setPopupContent(content)
        panel.setContentSize(size)
        panel.contentView = container
    }

    /// `surface` is the material behind the content. Controls stay outside it, as in a preview.
    convenience init(content: NSView, size: NSSize, surface: NSView, panel: NSPanel,
                     now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.init(panel: panel, size: size, now: now)
        panel.hasShadow = true
        // Until someone sets this, macOS sends a click on clear glass to the window
        // below. That click would close the popup.
        panel.ignoresMouseEvents = false
        let container = TabbedChooserContainer(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        for view in [surface, content] {
            view.frame = container.bounds
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
        }
        panel.setContentSize(size)
        panel.contentView = container
    }

    isolated deinit {
        if let localMouseDownMonitor { removeMonitor(localMouseDownMonitor) }
        if let globalRightMouseDownMonitor { removeMonitor(globalRightMouseDownMonitor) }
    }

    public func show(relativeTo rect: NSRect, of view: NSView, paneFrame: NSRect?) {
        guard let window = view.window, window.isVisible, let screen = window.screen else { dismiss(); return }
        present(anchorFrame: window.convertToScreen(view.convert(rect, to: nil)),
                paneFrame: paneFrame, screenFrame: screen.visibleFrame)
    }

    /// AppKit screen coordinates, independent of the strip panel's height or view flipping.
    func present(anchorFrame: NSRect, paneFrame: NSRect?, screenFrame: NSRect) {
        guard !dismissed else { return }
        let proposed = NSRect(x: anchorFrame.midX - contentSize.width / 2,
                              y: anchorFrame.minY - contentSize.height - 6,
                              width: contentSize.width, height: contentSize.height + topReserve)
        var frame = Self.clampedFrame(proposed, paneFrame: paneFrame, screenFrame: screenFrame)
        frame.size.height = max(1, frame.height - topReserve)
        panel.setFrame(frame, display: false)
        self.anchorFrame = anchorFrame
        presentedAt = now()
        isPresented = true
        if localMouseDownMonitor == nil {
            localMouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                // AppKit calls local monitors before dispatching to the clicked control.
                // Handle synchronously so an opener cannot close the chooser it creates.
                MainActor.assumeIsolated { self?.handleAppKitMouseDown(event) }
                return event
            }
        }
        if globalRightMouseDownMonitor == nil {
            globalRightMouseDownMonitor = addGlobalRightMouseMonitor { [weak self] point, timestamp in
                self?.handleMouseDown(at: point, timestamp: timestamp)
            }
        }
        // The same button opened a popup that is still leaving. Continue from what it shows.
        let previous = Self.leaving.first { $0.anchorFrame == anchorFrame }
        let pose = previous.map { WorkspacePanelMotion.Pose(of: $0.panel) }
        if takesKeyboard {
            previousKeyWindow = NSApp.keyWindow
            panel.makeKeyAndOrderFront(nil)
        } else {
            // Showing preserves focus; an inside click takes key status without app activation.
            panel.orderFrontRegardless()
        }
        if animates { WorkspacePanelMotion.reveal(panel, button: button, from: pose) }
        previous?.finishExit()
    }

    private var button: NSPoint { NSPoint(x: anchorFrame.midX, y: anchorFrame.midY) }

    public func handleMouseEvent(_ event: GlobalGestureEvent) {
        guard isPresented, event.kind == .leftMouseDown, event.button == 0 else { return }
        let mainFrame = NSScreen.screens.first?.frame ?? .zero
        let point = NSPoint(x: event.position.x, y: mainFrame.maxY - event.position.y)
        handleMouseDown(at: point, timestamp: Double(event.timestamp) / 1_000_000_000)
    }

    private func handleAppKitMouseDown(_ event: NSEvent) {
        guard event.type == .leftMouseDown || event.type == .rightMouseDown else { return }
        handleMouseDown(at: GlobalGestureEvent.screenLocation(of: event), timestamp: event.timestamp)
    }

    private func handleMouseDown(at point: NSPoint, timestamp: TimeInterval) {
        // A sheet such as Browse… is wider than its chooser and owns its clicks.
        guard isPresented, panel.attachedSheet == nil else { return }
        // A delayed sample from the opening click must not dismiss a newly opened chooser.
        if timestamp > 0, timestamp < presentedAt { return }
        if !(covers?(point) ?? panel.frame.contains(point)) { dismiss() }
    }

    public func dismiss() {
        guard !dismissed else { return }
        dismissed = true
        isPresented = false
        if let localMouseDownMonitor { removeMonitor(localMouseDownMonitor) }
        if let globalRightMouseDownMonitor { removeMonitor(globalRightMouseDownMonitor) }
        localMouseDownMonitor = nil
        globalRightMouseDownMonitor = nil
        // An open Browse… sheet holds the keyboard and closes with the panel's content,
        // so the panel must not stay behind it for an exit.
        let leaves = animates && panel.isVisible && panel.screen != nil && panel.attachedSheet == nil
        returnKeyboard(keepingPanel: leaves)
        if leaves {
            panel.ignoresMouseEvents = true
            Self.leaving.append(self)
            // AppKit's fade of a whole window can jump to its end. The content fades evenly,
            // but a window shadow would stay behind as an outline.
            panel.hasShadow = false
            WorkspacePanelMotion.retire(panel, edge: nil, button: button) { [weak self] in self?.finishExit() }
        } else {
            finishExit()
        }
        let callback = onDismiss
        onDismiss = nil
        callback?()
    }

    private func finishExit() {
        Self.leaving.removeAll { $0 === self }
        panel.orderOut(nil)
        let finish = finish
        self.finish = nil
        finish?()
    }

    /// Ordering a key panel out gives the keyboard back to the window that had it.
    /// A panel that still plays its exit must stay on screen, so an invisible panel
    /// takes the keyboard from it and is ordered out in its place.
    private func returnKeyboard(keepingPanel: Bool) {
        guard panel.isKeyWindow else { return }
        if keepingPanel, let keys = panel as? any KeyboardPanel {
            keys.keyboard = false
            let handover = TabbedChooserPanel(contentRect: NSRect(origin: panel.frame.origin, size: NSSize(width: 1, height: 1)),
                                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            handover.isReleasedWhenClosed = false
            handover.alphaValue = 0
            handover.ignoresMouseEvents = true
            handover.animationBehavior = .none
            handover.level = panel.level
            handover.makeKeyAndOrderFront(nil)
            handover.orderOut(nil)
        } else {
            panel.orderOut(nil)
        }
        // Among this application's own windows AppKit chooses the next one by
        // itself. Return to the exact window instead.
        if let previousKeyWindow, previousKeyWindow.isVisible { previousKeyWindow.makeKey() }
    }

    /// Prefer the full pane on each axis where the chooser fits; otherwise use the display.
    static func clampedFrame(_ frame: NSRect, paneFrame: NSRect?, screenFrame: NSRect) -> NSRect {
        guard !screenFrame.isEmpty else { return frame }
        let pane = paneFrame?.intersection(screenFrame) ?? .zero
        var result = frame
        result.size.width = min(frame.width, screenFrame.width)
        result.size.height = min(frame.height, screenFrame.height)
        let horizontal = !pane.isEmpty && result.width <= pane.width ? pane : screenFrame
        let vertical = !pane.isEmpty && result.height <= pane.height ? pane : screenFrame
        result.origin.x = min(max(result.minX, horizontal.minX), horizontal.maxX - result.width)
        result.origin.y = min(max(result.minY, vertical.minY), vertical.maxY - result.height)
        return result
    }
}


@MainActor class TabbedChooserPanel: NSPanel, KeyboardPanel {
    var onCancel: (() -> Void)?
    var keyboard = true
    override var canBecomeKey: Bool { keyboard }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            // Shapes and buttons need Escape even when no text field takes focus.
            // Keep .nonactivatingPanel so the other application stays active.
            makeKey()
        }
        // Let text editing cancel composition or clear search before the panel closes.
        if event.type == .keyDown, event.keyCode == 53, !(firstResponder is NSTextView) {
            onCancel?()
            return
        }
        super.sendEvent(event)
    }
}

@MainActor private final class TabbedChooserContainer: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
