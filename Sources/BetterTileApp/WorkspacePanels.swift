// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI

/// Hover never takes focus. An explicit search or keyboard request can
/// give the nonactivating drawer a text or navigation responder.
@MainActor final class WorkspacePanels {
    private var switcher: WorkspacePanel?
    private var control: WorkspacePanel?
    private var drawer: WorkspacePanel?
    /// A parked control is ordered out but keeps its host for the next slide.
    private var controlParked = false
    private var dockPointer: NSPoint?
    private var drawerEdge: DockCompanionPlacement.Edge?
    /// Panels that already lost their role and only finish their exit. They
    /// take no clicks.
    private var retiring: [(panel: WorkspacePanel, finished: () -> Void)] = []
    var isRetiring: Bool { !retiring.isEmpty }
    /// Tests can animate a panel that never reaches the screen.
    var animatesExit: @MainActor (NSPanel) -> Bool = { $0.isVisible && $0.screen != nil }
    private var onDismiss: (() -> Void)?
    private var drawerBody: NSRect?
    private var searchExpanded = false
    private var stopObserving: (() -> Void)?
    private let present: (NSPanel) -> Bool
    struct AreaRequest {
        let focused: DisplayID?
        let preference: SwitcherDisplay
    }
    let switcherArea: (AreaRequest) -> NSRect?
    private let observeClicks: (@escaping @MainActor (NSPoint, TimeInterval) -> Void) -> () -> Void

    convenience init() {
        self.init(present: { panel in
            (panel as? WorkspacePanel)?.trackTransparentRegions()
            if panel.canBecomeKey {
                if !panel.isKeyWindow { panel.makeKeyAndOrderFront(nil) }
                return panel.isKeyWindow
            }
            if !panel.isVisible || !panel.isOnActiveSpace { panel.orderFrontRegardless() }
            return true
        }, switcherArea: { request in
            let screens = NSScreen.screens.map { screen in
                let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
                    .map { DisplayID(rawValue: $0.stringValue) }
                return (id, screen.frame, screen.visibleFrame)
            }
            return Self.preferredArea(focused: request.focused, pointer: NSEvent.mouseLocation,
                                      screens: screens, preference: request.preference)
        }, observeClicks: Self.observeMouseDown)
    }

    /// NSScreen.screens starts with the primary display. NSScreen.main
    /// can still refer to the last panel that received keyboard input.
    static func preferredArea(focused: DisplayID?, pointer: NSPoint,
                              screens: [(id: DisplayID?, frame: NSRect, visible: NSRect)],
                              preference: SwitcherDisplay = .pointer) -> NSRect? {
        let usable = screens.filter { !$0.visible.isEmpty }
        let app = focused.flatMap { id in usable.first { $0.id == id }?.visible }
        let cursor = usable.first { $0.frame.contains(pointer) }?.visible
        switch preference {
        case .pointer: return cursor ?? app ?? usable.first?.visible
        case .activeWindow: return app ?? cursor ?? usable.first?.visible
        case .main: return usable.first?.visible
        }
    }

    init(present: @escaping (NSPanel) -> Bool, switcherArea: @escaping (AreaRequest) -> NSRect?,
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
        guard let area = resolvedArea ?? switcherArea(.init(focused: nil, preference: .pointer)),
              !area.isEmpty, area.height > DetachedSearchGeometry.space else {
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
        let top = area.maxY - DetachedSearchGeometry.space
        let size = NSSize(width: min(preferredSize.width, area.width), height: min(preferredSize.height, top - area.minY))
        let y = min(area.midY - size.height / 2, top - size.height)
        let frame = NSRect(x: area.midX - size.width / 2, y: y, width: size.width, height: size.height)
        panel.update(frame: frame, content: content, searchable: true)
        let opening = !panel.isVisible
        if !present(panel) { panel.onCancel?() }
        else if opening { WorkspacePanelMotion.reveal(panel) }
    }

    func hideSwitcher() {
        let panel = switcher
        switcher = nil
        panel?.dismiss()
    }

    func resumeCycling(holding modifier: NSEvent.ModifierFlags) {
        switcher?.onOptionRelease = nil
        switcher?.heldModifier = modifier
    }

    /// Option-click can close or minimize every window in an application.
    /// Keep the request scoped to this panel until Option is up. A different
    /// action, dismissal or loss of focus cancels it.
    func afterOptionRelease(flags: NSEvent.ModifierFlags = NSEvent.modifierFlags, _ action: @escaping () -> Void) {
        guard let switcher else { return }
        if flags.contains(.option) { switcher.onOptionRelease = action }
        else { action() }
    }

    /// Show the control in AppKit screen coordinates. `frame` is the full
    /// control and `visible` its part on the display, or the folded handle.
    /// With `parked`, prepare the host while the panel stays ordered out.
    func showControl(frame: NSRect, visible: NSRect? = nil, content: AnyView, interactive: Bool = true,
                     holdsClicks: Bool = false, parked: Bool = false, opacity: Double = 1, cornerRadius: CGFloat = 0) {
        let panel = control ?? WorkspacePanel(keyboard: false)
        control = panel
        // The bar arrives with each desktop, not a moment later. It never
        // shows over a full-screen app.
        let behavior: NSWindow.CollectionBehavior = [.transient, .ignoresCycle, .canJoinAllSpaces]
        if panel.collectionBehavior != behavior { panel.collectionBehavior = behavior }
        panel.hasShadow = false
        panel.showControl(frame: visible ?? frame, contentFrame: frame, content: content,
                          interactive: interactive && !parked, holdsClicks: holdsClicks && !parked, cornerRadius: cornerRadius)
        if panel.alphaValue != opacity { panel.alphaValue = opacity }
        controlParked = parked
        if parked { panel.orderOut(nil) } else { _ = present(panel) }
    }

    /// Bring the same panel back to the front after a pause, without a new host.
    func returnControl() {
        guard let control, !controlParked else { return }
        _ = present(control)
    }

    /// The bar moves to another display. Fade the old panel where it is.
    func retireControl() {
        guard let control, !controlParked, animatesExit(control) else { return }
        endBarKeyboard()
        self.control = nil
        retire(control, edge: nil) {}
    }

    /// The bar and passive previews share the Dock observer's movement
    /// checks. Keep the sample for panels that move under a still pointer.
    func updateControlPointer(at point: NSPoint) {
        dockPointer = point
        if !controlParked { control?.updatePointer(at: point) }
        if onDismiss == nil { drawer?.updatePointer(at: point) }
    }

    /// Move the existing control without a new SwiftUI root or host. Both
    /// rectangles use AppKit screen coordinates. `frame` is the part of the
    /// control on its display. `contentFrame` is the full, uncut control at
    /// its current position; it keeps the size of the last `showControl`.
    /// An invalid request parks the control and returns false, so a stale
    /// panel never stays on screen.
    @discardableResult
    func moveControl(frame: NSRect, contentFrame: NSRect, interactive: Bool, holdsClicks: Bool = false, opacity: Double = 1) -> Bool {
        guard let panel = control else { return false }
        if !interactive { endBarKeyboard() }
        guard panel.moveControl(frame: frame, contentFrame: contentFrame, interactive: interactive, holdsClicks: holdsClicks) else {
            parkControl()
            return false
        }
        if panel.alphaValue != opacity { panel.alphaValue = opacity }
        controlParked = false
        _ = present(panel)
        return true
    }

    var controlTakesClicks: Bool { (control?.contentView as? WorkspaceControlClipView)?.exposesContent == true }

    /// Order the control out between slides. Keep its host for `moveControl`.
    /// `hideControl` releases it.
    func parkControl() {
        guard let control else { return }
        endBarKeyboard()
        controlParked = true
        control.parkControl()
    }

    /// Reposition the same preview without restarting its animation, body
    /// or keyboard session when the Dock magnifies the originating icon.
    func movePreview(to frame: NSRect) -> Bool {
        guard let drawer, onDismiss == nil, !searchExpanded, drawerBody?.size == frame.size else { return false }
        drawerBody = frame
        drawer.setFrameOrigin(frame.origin)
        if let dockPointer { drawer.updatePointer(at: dockPointer) }
        return true
    }

    /// The owner tracks hover and dismisses previews when the pointer leaves.
    func showDrawer(frame: NSRect, content: AnyView, edge: DockCompanionPlacement.Edge = .bottom) {
        if onDismiss != nil { hideDrawer() }
        updateDrawer(frame: frame, content: content, edge: edge)
    }

    private func updateDrawer(frame: NSRect, content: AnyView, edge: DockCompanionPlacement.Edge,
                              searchable: Bool = false) {
        let panel = drawer ?? WorkspacePanel(keyboard: false)
        drawer = panel
        let opening = !panel.isVisible
        drawerBody = frame
        drawerEdge = edge
        panel.update(frame: frame, content: content, searchable: searchable)
        if !searchable, let dockPointer { panel.updatePointer(at: dockPointer) }
        if present(panel), opening { WorkspacePanelMotion.reveal(panel, edge: edge) }
    }

    func showDrawer(frame: NSRect, content: AnyView, edge: DockCompanionPlacement.Edge = .bottom,
                    onDismiss: @escaping () -> Void) {
        if self.onDismiss == nil && drawerHasKeyboard { hideDrawer() }
        updateDrawer(frame: frame, content: content, edge: edge, searchable: true)
        self.onDismiss = onDismiss
        guard stopObserving == nil else { return }
        let openedAt = ProcessInfo.processInfo.systemUptime
        stopObserving = observeClicks { [weak self, weak drawer] point, timestamp in
            // The control handles its own toggle. Dismissing on its mouse-down
            // would reopen the drawer on mouse-up.
            guard let self, let drawer, drawer === self.drawer, let onDismiss = self.onDismiss,
                  timestamp == 0 || timestamp >= openedAt,
                  !drawer.containsSurface(at: point),
                  controlParked || control?.containsSurface(at: point) != true else { return }
            hideDrawer()
            onDismiss()
        }
    }

    private func stopWatchingDrawer() {
        onDismiss = nil
        stopObserving?()
        stopObserving = nil
    }

    /// Hover never changes focus. Only an explicit click in the preview
    /// header may lend this nonactivating panel keyboard focus.
    var drawerHasKeyboard: Bool { drawer?.canBecomeKey == true }

    func requestDrawerKeyboard(onCancel: @escaping () -> Void) -> Bool {
        guard onDismiss == nil else { return false }
        return borrowKeyboard(onCancel: onCancel)
    }

    /// Grow only toward the top. AppKit's bottom-left origin and the
    /// drawer's bottom alignment keep every row under the same pixel.
    func beginDrawerSearch(_ presentation: DetachedSearchPresentation? = nil) -> Bool {
        guard let drawer, drawerBody != nil, onDismiss != nil else { return false }
        guard !searchExpanded else { return true }
        guard borrowKeyboard(onCancel: { [weak self, weak drawer] in
            guard let self, let drawer, drawer === self.drawer, let onDismiss else { return }
            hideDrawer()
            onDismiss()
        }) else { return false }
        searchExpanded = true
        drawer.setSearchExpanded(true, tracking: presentation)
        return true
    }

    func endDrawerSearch() {
        guard searchExpanded, let drawer else { return }
        searchExpanded = false
        drawer.onCancel = nil
        drawer.delegate = nil
        drawer.endEditing(for: nil)
        drawer.makeFirstResponder(nil)
        drawer.keyboard = false
        drawer.setSearchExpanded(false)
        if drawer.isKeyWindow {
            // Let AppKit return focus to the prior app. Restore the same
            // nonactivating panel in this turn, without another reveal.
            drawer.orderOut(nil)
            if drawer === self.drawer { _ = present(drawer) }
        }
    }

    private func borrowKeyboard(onCancel: @escaping () -> Void) -> Bool {
        guard let drawer else { return false }
        if drawer.canBecomeKey { return true }
        drawer.keyboard = true
        drawer.delegate = drawer
        drawer.onCancel = onCancel
        guard present(drawer), self.drawer === drawer else {
            drawer.onCancel = nil
            drawer.delegate = nil
            drawer.keyboard = false
            return false
        }
        return true
    }

    /// The panel loses its role at once. With `animated`, its last picture
    /// leaves toward the Dock. `finished` runs when nothing shows any more.
    func hideDrawer(animated: Bool = false, finished: @escaping () -> Void = {}) {
        searchExpanded = false
        drawerBody = nil
        stopWatchingDrawer()
        guard let panel = drawer else { finished(); return }
        drawer = nil
        // A key panel returns focus to the previous app without a delay.
        guard animated, !panel.canBecomeKey, animatesExit(panel) else {
            panel.dismiss()
            finished()
            return
        }
        retire(panel, edge: drawerEdge, finished: finished)
    }

    private func retire(_ panel: WorkspacePanel, edge: DockCompanionPlacement.Edge?, finished: @escaping () -> Void) {
        panel.isRetired = true
        panel.ignoresMouseEvents = true
        retiring.append((panel, finished))
        WorkspacePanelMotion.retire(panel, edge: edge) { [weak self, weak panel] in
            guard let self, let panel, let index = retiring.firstIndex(where: { $0.panel === panel }) else { return }
            let entry = retiring.remove(at: index)
            entry.panel.dismiss()
            entry.finished()
        }
    }

    private func finishRetiring() {
        let panels = retiring
        retiring.removeAll()
        for entry in panels {
            entry.panel.dismiss()
            entry.finished()
        }
    }

    var barHasKeyboard: Bool { control?.canBecomeKey == true }

    /// Only a deliberate navigation button press can borrow the keyboard.
    /// Release it on Escape, a slide, a fold or another window becoming key.
    func requestBarKeyboard() -> Bool {
        guard let control, !controlParked, !control.ignoresMouseEvents, !drawerHasKeyboard, switcher == nil else { return false }
        if control.keyboard { return control.isKeyWindow }
        control.keyboard = true
        control.delegate = control
        control.onCancel = { [weak self, weak control] in
            guard let self, self.control === control else { return }
            endBarKeyboard()
        }
        guard present(control), self.control === control else {
            control.onCancel = nil
            control.delegate = nil
            control.keyboard = false
            return false
        }
        return true
    }

    func endBarKeyboard() {
        guard let control, control.keyboard else { return }
        control.onCancel = nil
        control.delegate = nil
        control.keyboard = false
        control.makeFirstResponder(nil)
        if control.isKeyWindow {
            control.orderOut(nil)
            if control === self.control && !controlParked { _ = present(control) }
        }
    }

    /// Other content can now be where the user clicked.
    func forgetHeldClick() { (control?.contentView as? WorkspaceControlClipView)?.forgetHeldClick() }

    func hideControl() {
        controlParked = false
        control?.dismiss()
        control = nil
    }

    func hideDock() {
        dockPointer = nil
        hideDrawer()
        hideControl()
        finishRetiring()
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

@MainActor final class WorkspacePanel: NSPanel, NSWindowDelegate {
    var keyboard: Bool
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

    /// The panel only finishes its exit animation.
    var isRetired = false
    private var searchableBodySize: CGSize?
    private var expanded = false
    private var searchMaterial: CGRect?
    private var pointerMonitors: [Any] = []
    private var pointerIsInside = false

    func update(frame: NSRect, content: AnyView, searchable: Bool) {
        // A shadow calculated from the bounding rectangle of two glass
        // surfaces can leave an outline over the gap as the field expands.
        hasShadow = !searchable
        searchableBodySize = searchable ? frame.size : nil
        var bounds = frame
        if expanded { bounds.size.height += DetachedSearchGeometry.space }
        if self.frame != bounds { setFrame(bounds, display: false) }
        if let host = contentView as? WorkspaceHostingView {
            host.rootView = content
        } else {
            let host = WorkspaceHostingView(rootView: content)
            host.sizingOptions = []
            host.frame = NSRect(origin: .zero, size: bounds.size)
            contentView = host
        }
    }

    func setSearchExpanded(_ open: Bool, tracking presentation: DetachedSearchPresentation? = nil) {
        guard let bodySize = searchableBodySize, expanded != open else { return }
        expanded = open
        presentation?.panel = self
        searchMaterial = presentation == nil ? nil : .zero
        var bounds = frame
        bounds.size.height = bodySize.height + (open ? DetachedSearchGeometry.space : 0)
        setFrame(bounds, display: false)
        if !pointerMonitors.isEmpty { updatePointer(at: NSEvent.mouseLocation) }
    }

    func updateSearchMaterial(_ frame: CGRect) {
        guard expanded, searchMaterial != frame else { return }
        searchMaterial = frame
        // A stationary pointer can become covered or uncovered without
        // a mouse move when the user opens or reverses search by keyboard.
        if !pointerMonitors.isEmpty { updatePointer(at: NSEvent.mouseLocation) }
    }

    func containsSurface(at point: NSPoint) -> Bool {
        guard !isRetired, frame.contains(point) else { return false }
        if let clip = contentView as? WorkspaceControlClipView {
            return clip.containsControl(convertPoint(fromScreen: point))
        }
        // A preview has the same rounded glass as a picker, but its body
        // always fills the panel and never reserves a search band.
        let bodySize = searchableBodySize ?? frame.size
        return DetachedSearchGeometry.contains(convertPoint(fromScreen: point),
                                                body: CGRect(origin: .zero, size: bodySize), expanded: expanded,
                                                material: searchMaterial)
    }

    /// An NSView returning nil cannot pass the click to another application.
    /// Exclude the whole panel while the pointer crosses a transparent pixel.
    /// Only an explicit picker uses these movement monitors, never hover.
    func trackTransparentRegions() {
        guard searchableBodySize != nil else { return }
        updatePointer(at: NSEvent.mouseLocation)
        guard pointerMonitors.isEmpty else { return }
        acceptsMouseMovedEvents = true
        let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            MainActor.assumeIsolated { self?.updatePointer(at: NSEvent.mouseLocation) }
            return event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updatePointer(at: NSEvent.mouseLocation)
                self?.deliverMove(at: NSEvent.mouseLocation)
            }
        }
        pointerMonitors = [local, global].compactMap { $0 }
    }

    /// The picker takes the keyboard but leaves its application in the background. macOS
    /// then sends most pointer moves to the application in front, and the cards lose hover.
    /// Give the panel each move over it, and one more after the pointer leaves.
    func deliverMove(at point: NSPoint) {
        let inside = !ignoresMouseEvents && frame.contains(point)
        guard inside || pointerIsInside else { return }
        pointerIsInside = inside
        guard let move = NSEvent.mouseEvent(with: .mouseMoved, location: convertPoint(fromScreen: point), modifierFlags: NSEvent.modifierFlags,
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
        sendEvent(move)
    }

    func updatePointer(at point: NSPoint) {
        let clip = contentView as? WorkspaceControlClipView
        let holds = clip?.holdsClicks == true
        let parked = isRetired || clip?.exposesContent == false && !holds
        let surface = holds ? clip?.covers(convertPoint(fromScreen: point)) == true : containsSurface(at: point)
        let ignore = parked || frame.contains(point) && !surface
        if ignoresMouseEvents != ignore { ignoresMouseEvents = ignore }
    }

    /// The control keeps one fixed-size host inside a clipping view. A slide
    /// moves the window over the visible part and shifts the host inside it.
    func showControl(frame: NSRect, contentFrame: NSRect? = nil, content: AnyView, interactive: Bool,
                     holdsClicks: Bool = false, cornerRadius: CGFloat) {
        let contentFrame = contentFrame ?? frame
        let clip = contentView as? WorkspaceControlClipView ?? {
            let clip = WorkspaceControlClipView(frame: NSRect(origin: .zero, size: frame.size))
            contentView = clip
            // Until someone sets this, macOS sends a click on a clear pixel to
            // the window below. The glass of a bar that never slid is clear.
            ignoresMouseEvents = false
            return clip
        }()
        let host: WorkspaceHostingView
        if let existing = clip.host {
            existing.rootView = content
            host = existing
        } else {
            host = WorkspaceHostingView(rootView: content)
            host.sizingOptions = []
            host.autoresizingMask = []
            clip.addSubview(host)
        }
        clip.expandedRadius = cornerRadius
        if host.frame.size != contentFrame.size { host.setFrameSize(contentFrame.size) }
        placeControl(frame: frame, contentFrame: contentFrame, interactive: interactive, holdsClicks: holdsClicks, clip: clip, host: host)
    }

    func moveControl(frame: NSRect, contentFrame: NSRect, interactive: Bool, holdsClicks: Bool = false) -> Bool {
        guard let clip = contentView as? WorkspaceControlClipView, let host = clip.host,
              Self.canClip(frame: frame, contentFrame: contentFrame, hostSize: host.frame.size) else { return false }
        placeControl(frame: frame, contentFrame: contentFrame, interactive: interactive, holdsClicks: holdsClicks, clip: clip, host: host)
        return true
    }

    /// The visible part must lie inside the full control. A moving window
    /// rounds outward to whole points, so allow less than one more.
    static func canClip(frame: NSRect, contentFrame: NSRect, hostSize: NSSize) -> Bool {
        guard frame.width >= 1, frame.height >= 1,
              abs(contentFrame.width - hostSize.width) < 0.5,
              abs(contentFrame.height - hostSize.height) < 0.5 else { return false }
        return contentFrame.insetBy(dx: -1, dy: -1).contains(frame)
    }

    func parkControl() {
        ignoresMouseEvents = true
        (contentView as? WorkspaceControlClipView)?.exposesContent = false
        (contentView as? WorkspaceControlClipView)?.holdsClicks = false
        (contentView as? WorkspaceControlClipView)?.heldClick = nil
        orderOut(nil)
    }

    private func placeControl(frame: NSRect, contentFrame: NSRect, interactive: Bool, holdsClicks: Bool = false,
                              clip: WorkspaceControlClipView, host: WorkspaceHostingView) {
        let origin = NSPoint(x: contentFrame.minX - frame.minX, y: contentFrame.minY - frame.minY)
        // One transaction carries the window frame and the host offset, with
        // no implicit animation. Draw before commit so an ordered-out panel
        // never comes back with the previous slide position.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.exposesContent = interactive
        clip.holdsClicks = holdsClicks
        if self.frame != frame { setFrame(frame, display: false) }
        let bounds = NSRect(origin: .zero, size: frame.size)
        if clip.frame != bounds { clip.frame = bounds }
        if host.frame.origin != origin { host.setFrameOrigin(origin) }
        updatePointer(at: NSEvent.mouseLocation)
        displayIfNeeded()
        CATransaction.commit()
        clip.finishHeldClick()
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
        // Once typing starts, the field editor owns Backspace, the arrows and
        // the other non-text keys. Remove only the held modifier, so a key acts
        // as it does after release: Backspace deletes one character and Up or
        // Down moves the selection instead of the caret.
        if let editor = host.field.currentEditor() as? NSTextView, firstResponder === editor,
           let characters = event.characters,
           flags.contains(.function) || characters.rangeOfCharacter(from: .controlCharacters) != nil {
            guard let key = NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow, modifierFlags: flags,
                      timestamp: event.timestamp, windowNumber: windowNumber, context: nil, characters: characters,
                      charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? characters,
                      isARepeat: event.isARepeat, keyCode: event.keyCode) else { return false }
            editor.keyDown(with: key)
            return true
        }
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
                    if let host, !host.focusSearch() { return false }
                    field.selectText(nil)
                    return true
                }
            } else if handleHeldKey(event) {
                return true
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
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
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
        for monitor in pointerMonitors { NSEvent.removeMonitor(monitor) }
        pointerMonitors.removeAll()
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
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let panel = window as? WorkspacePanel {
            let screen = panel.convertPoint(toScreen: superview?.convert(point, to: nil) ?? point)
            guard panel.containsSurface(at: screen) else { return nil }
        }
        return super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Clips the Desktop Bar host to the visible part of a slide. A partial or
/// parked control takes no clicks and shows no accessibility children.
@MainActor final class WorkspaceControlClipView: NSView {
    var exposesContent = true
    /// The bar slides in. A click must not reach the window below. It waits
    /// here until the bar rests.
    var holdsClicks = false
    /// Where a held click began, in the full control's own coordinates.
    /// `end` is how far away the button was released.
    fileprivate(set) var heldClick: (point: NSPoint, screen: NSPoint, time: TimeInterval, end: CGSize?)?
    /// SwiftUI controls answer only events that come through their window.
    /// A test window is not on screen and routes none.
    var deliver: (NSWindow, NSEvent) -> Void = { $0.sendEvent($1) }
    /// A later click is no longer what the user saw.
    static let longestHold = 1.0
    var expandedRadius: CGFloat = 0
    /// The shape of a bar with a chevron, also while it opens and closes.
    weak var foldRegion: DesktopBarFoldRegion.Region?

    /// A settled clip smaller than the host is the folded capsule. Slides
    /// are noninteractive and never expose their partial control.
    func containsControl(_ point: NSPoint) -> Bool { exposesContent && covers(point) }

    /// Whether the visible shape is here, also while it takes no clicks.
    func covers(_ point: NSPoint) -> Bool {
        guard bounds.contains(point), let host else { return false }
        if let foldRegion, foldRegion.isDescendant(of: host) { return foldRegion.contains(point, from: self) }
        let folded = host.frame.width > bounds.width + 0.5 || host.frame.height > bounds.height + 0.5
        let radius = folded ? min(bounds.width, bounds.height) / 2 : expandedRadius
        if radius <= 0 || bounds.insetBy(dx: radius, dy: 0).contains(point)
            || bounds.insetBy(dx: 0, dy: radius).contains(point) { return true }
        return RoundedRectangle(cornerRadius: radius, style: .continuous).covers(point, in: bounds)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = true
        autoresizesSubviews = false
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { nil }

    fileprivate var host: WorkspaceHostingView? { subviews.first as? WorkspaceHostingView }
    /// The fixed-size host, for tests.
    var hostedView: NSView? { host }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if holdsClicks { return covers(local) ? self : nil }
        return containsControl(local) ? super.hitTest(point) : nil
    }

    override func mouseDown(with event: NSEvent) {
        guard holdsClicks, let host, event.modifierFlags.isDisjoint(with: [.control, .option, .command, .shift]) else { return }
        heldClick = (host.convert(event.locationInWindow, from: nil), Self.screenPoint(event), event.timestamp, nil)
    }

    override func mouseUp(with event: NSEvent) {
        // The release of a click that was not kept changes nothing.
        guard let start = heldClick?.screen, heldClick?.end == nil else { return }
        let end = Self.screenPoint(event)
        heldClick?.end = CGSize(width: end.x - start.x, height: end.y - start.y)
        finishHeldClick()
    }

    /// The bar moves under a still pointer, so its window can't tell whether
    /// the pointer moved.
    private static func screenPoint(_ event: NSEvent) -> NSPoint {
        guard let point = event.cgEvent?.location else { return event.locationInWindow }
        return NSPoint(x: point.x, y: -point.y)
    }

    func forgetHeldClick() { heldClick = nil }

    /// Give a complete click to the resting control, at the place the user
    /// clicked. A bar that turns around forgets it.
    fileprivate func finishHeldClick() {
        guard let click = heldClick else { return }
        let age = ProcessInfo.processInfo.systemUptime - click.time
        guard exposesContent || holdsClicks, age < Self.longestHold else { heldClick = nil; return }
        guard exposesContent, let end = click.end else { return }
        heldClick = nil
        // The click can place the bar again. Let this placement end first.
        DispatchQueue.main.async { [weak self] in
            guard let self, exposesContent, let window, let host else { return }
            let point = host.convert(click.point, to: nil)
            // A release beside the button cancels, as on a bar that rests.
            let release = NSPoint(x: point.x + end.width, y: point.y + end.height)
            for (type, point) in [(NSEvent.EventType.leftMouseDown, point), (.leftMouseUp, release)] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
                ) else { return }
                deliver(window, event)
            }
        }
    }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { exposesContent ? super.accessibilityChildren() : [] }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        let visible = MainActor.assumeIsolated { (window as? WorkspacePanel)?.containsSurface(at: point) == true }
        return visible ? super.accessibilityHitTest(point) : nil
    }
}

/// Animate only presentation. Selection, hit testing and dismissal are immediate.
@MainActor enum WorkspacePanelMotion {
    static func reveal(_ panel: NSPanel, edge: DockCompanionPlacement.Edge? = nil) {
        guard panel.isVisible, let screen = panel.screen, let layer = panel.contentView?.layer else { return }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // Dock panels keep a short fade with Reduce Motion. The switcher
        // answers a key press and appears at once.
        guard !reduced || edge != nil else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = reduced ? 0 : 0.58
        fade.toValue = 1
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        fade.duration = panel.canBecomeKey ? 0.11 : 0.12
        fade.preferredFrameRateRange = range(maximum: screen.maximumFramesPerSecond)
        layer.add(fade, forKey: "BetterTileWorkspaceReveal")
        guard !reduced else { return }
        // Grow from the edge closest to the Dock. Animate the presentation
        // layer only so a fast click still lands on the final target.
        let entry = CABasicAnimation(keyPath: "transform")
        let transform = entryTransform(bounds: layer.bounds, flipped: panel.contentView?.isFlipped == true, edge: edge)
        entry.fromValue = transform
        entry.toValue = CATransform3DIdentity
        entry.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.84, 0.32, 1.0)
        entry.duration = edge == nil ? 0.115 : 0.165
        entry.preferredFrameRateRange = fade.preferredFrameRateRange
        layer.add(entry, forKey: "BetterTileWorkspaceScale")
    }

    static let exitDuration = 0.14

    /// The entrance in reverse. The window fades as a whole, including its
    /// shadow. The panel is already out of use while this plays.
    static func retire(_ panel: NSPanel, edge: DockCompanionPlacement.Edge?, finished: @escaping @MainActor () -> Void) {
        if edge != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
           let layer = panel.contentView?.layer {
            let exit = CABasicAnimation(keyPath: "transform")
            exit.fromValue = layer.presentation()?.transform ?? CATransform3DIdentity
            exit.toValue = entryTransform(bounds: layer.bounds, flipped: panel.contentView?.isFlipped == true, edge: edge)
            exit.timingFunction = CAMediaTimingFunction(name: .easeIn)
            exit.duration = exitDuration
            exit.fillMode = .forwards
            exit.isRemovedOnCompletion = false
            exit.preferredFrameRateRange = range(maximum: panel.screen?.maximumFramesPerSecond ?? 60)
            layer.removeAnimation(forKey: "BetterTileWorkspaceScale")
            layer.add(exit, forKey: "BetterTileWorkspaceExit")
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = exitDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { finished() }
        }
    }

    static func entryTransform(bounds: CGRect, flipped: Bool, edge: DockCompanionPlacement.Edge?) -> CATransform3D {
        var anchor = CGPoint(x: bounds.midX, y: bounds.midY)
        var sx = 0.982, sy = 0.982
        switch edge {
        case .bottom:
            anchor.y = flipped ? bounds.maxY : bounds.minY
            sx = 0.978
            sy = 0.86
        case .left, .right:
            anchor.x = edge == .left ? bounds.minX : bounds.maxX
            sx = 0.86
            sy = 0.978
        case nil: break
        }
        let translation = CATransform3DMakeTranslation(anchor.x * (1 - sx), anchor.y * (1 - sy), 0)
        return CATransform3DScale(translation, sx, sy, 1)
    }

    static func range(maximum: Int) -> CAFrameRateRange {
        let rate = Float(maximum > 0 ? min(maximum, 120) : 60)
        return .init(minimum: min(60, rate), maximum: rate, preferred: rate)
    }
}
