import AppKit
import BetterTileCore

/// A display-wide chooser. Preview callbacks draw chrome only; Apply is the
/// only callback that can request a layout mutation.
@MainActor
final class TabbedLayoutGallery: NSObject {
    let content: TabbedLayoutGalleryView
    let presenter: TabbedChooserPresenter
    var onDismiss: (() -> Void)?
    private var dismissed = false

    init(state: TabbedLayoutState, onPreview: @escaping (TabbedPreset?, TabbedPresetGrouping) -> Void,
         onApply: @escaping (TabbedPreset, TabbedPresetGrouping) -> Void,
         appearance: OverlayAppearance = OverlayAppearance(), surface: NSView? = nil,
         presenterFactory: ((NSView, NSSize) -> TabbedChooserPresenter)? = nil) {
        content = TabbedLayoutGalleryView(current: Self.currentPreset(for: state),
                                          onGlass: PopupGlass.showsGlass(appearance, options: PopupGlass.systemDisplayOptions()))
        presenter = presenterFactory?(content, content.frame.size)
            ?? TabbedChooserPresenter(content: content, size: content.frame.size,
                                      surface: surface ?? Self.popupGlass(appearance), panel: TabbedChooserPanel(
                contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false))
        super.init()
        content.onPreview = onPreview
        content.onApply = { [weak self] preset, grouping in
            self?.cancel()
            onApply(preset, grouping)
        }
        content.onCancel = { [weak self] in self?.cancel() }
        presenter.onDismiss = { [weak self] in self?.finish() }
    }

    private static func popupGlass(_ appearance: OverlayAppearance) -> NSView {
        let glass = OverlayGlassView()
        glass.cornerRadius = FloatingPanelStyle.panelRadius
        glass.isPopup = true
        glass.overlayAppearance = appearance
        return glass
    }

    func show(relativeTo rect: NSRect, of view: NSView, paneFrame: NSRect? = nil) {
        presenter.show(relativeTo: rect, of: view, paneFrame: paneFrame)
    }

    func cancel() { presenter.dismiss() }

    private func finish() {
        guard !dismissed else { return }
        dismissed = true
        content.onPreview?(nil, content.grouping)
        content.onPreview = nil
        content.onApply = nil
        onDismiss?()
        onDismiss = nil
    }

    static func currentPreset(for state: TabbedLayoutState) -> TabbedPreset? {
        let bounds = BTRect(x: 0, y: 0, width: 1000, height: 1000)
        let frames = state.frames(in: bounds)
        return TabbedPreset.allCases.first { preset in
            guard preset.paneCount == state.panes.count else { return false }
            var template = TabbedLayoutState(preset: preset).layout
            template.metrics = state.layout.metrics
            guard let sample = TabbedLayoutState(adopting: template) else { return false }
            let expected = sample.frames(in: bounds)
            return zip(state.panes, sample.panes).allSatisfy { actual, pane in
                guard let a = frames[actual.id], let b = expected[pane.id] else { return false }
                return abs(a.minX - b.minX) < 0.01 && abs(a.minY - b.minY) < 0.01
                    && abs(a.size.width - b.size.width) < 0.01 && abs(a.size.height - b.size.height) < 0.01
            }
        }
    }
}

/// The panes of the layout under the pointer. They look like a drop preview and fade with the gallery.
/// One clear window covers the display while the gallery is open. A new window for each pane reaches
/// the screen too late: the old panes are gone before it shows, and its own fade is almost over.
/// A pane that two layouts share stays on screen, so only the difference between them changes.
@MainActor
final class TabbedGalleryPreview {
    static let fadeKey = "BetterTileGalleryPreview"
    private let capturePolicy: OverlayCapturePolicy
    private let panelFactory: () -> NSPanel
    private var panel: NSPanel?
    private var shown: [BTRect: NSView] = [:]
    private var leaving: [BTRect: (view: NSView, exit: Int)] = [:]
    private var exits = 0
    private var isOpen = false

    init(capturePolicy: OverlayCapturePolicy, panelFactory: @escaping () -> NSPanel) {
        self.capturePolicy = capturePolicy
        self.panelFactory = panelFactory
    }

    /// The window is on screen before the pointer reaches a choice.
    @discardableResult func open(over bounds: BTRect) -> NSPanel {
        isOpen = true
        let panel = panel ?? makePanel()
        let frame = CoordinateConverter.toAppKit(bounds, mainScreenFrame: NSScreen.screens.first?.frame ?? .zero)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        if !panel.isVisible { panel.orderFrontRegardless() }
        return panel
    }

    func show(_ frames: [BTRect], over bounds: BTRect) {
        guard let content = open(over: bounds).contentView else { return }
        for (frame, view) in shown where !frames.contains(frame) { fadeOut(view, frame) }
        for frame in frames where shown[frame] == nil {
            // A pane that is still leaving comes back from what it shows now.
            let view = leaving.removeValue(forKey: frame)?.view ?? PlacementWireframeView()
            shown[frame] = view
            // Core counts from the top of the display and AppKit from the bottom.
            view.frame = NSRect(x: frame.minX - bounds.minX, y: bounds.maxY - frame.maxY,
                                width: frame.size.width, height: frame.size.height)
                .insetBy(dx: BentoPreviewMetrics.motionPanelInset, dy: BentoPreviewMetrics.motionPanelInset)
            content.addSubview(view)
            view.layer?.add(TabbedTabView.fade(from: view.layer?.presentation()?.opacity ?? 0, to: 1), forKey: Self.fadeKey)
        }
    }

    func hide() {
        isOpen = false
        for (frame, view) in shown { fadeOut(view, frame) }
        closeIfEmpty()
    }

    /// A Space change or a hidden overlay leaves no time for a fade.
    func finishLeaving() {
        for pane in leaving.values { pane.view.removeFromSuperview() }
        leaving.removeAll()
        closeIfEmpty()
    }

    private func closeIfEmpty() {
        guard !isOpen, leaving.isEmpty else { return }
        panel?.orderOut(nil)
        panel = nil
    }

    private func fadeOut(_ view: NSView, _ frame: BTRect) {
        shown[frame] = nil
        guard let panel, let layer = view.layer else { return }
        exits += 1
        let exit = exits
        leaving[frame] = (view, exit)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                // The pane can be back on screen, or leave a second time.
                guard let self, self.leaving[frame]?.exit == exit else { return }
                self.leaving[frame] = nil
                view.removeFromSuperview()
                self.closeIfEmpty()
            }
        }
        WorkspacePanelMotion.leave(from: layer.presentation()?.opacity ?? 0, to: 0, keyPath: "opacity",
                                   key: Self.fadeKey, on: layer, of: panel)
        CATransaction.commit()
    }

    private func makePanel() -> NSPanel {
        let panel = panelFactory()
        // Above an empty pane, which a refresh can order to the front, and below the gallery.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.moveToActiveSpace, .transient, .ignoresCycle]
        capturePolicy.apply(to: panel)
        panel.contentView = NSView()
        panel.contentView?.wantsLayer = true
        self.panel = panel
        return panel
    }
}

@MainActor
final class TabbedLayoutGalleryView: NSView {
    let current: TabbedPreset?
    private(set) var selected: TabbedPreset?
    private(set) var grouping = TabbedPresetGrouping.keepTabGroups
    private(set) var choices: [TabbedLayoutChoiceButton] = []
    // Overlay buttons: the chooser is rarely key, so stock buttons would draw grey.
    let applyButton: NSButton = OverlayButton(title: "Apply", kind: .primary)
    let cancelButton: NSButton = OverlayButton(title: "Cancel", kind: .secondary)
    private let groupingControl = NSSegmentedControl(labels: ["Keep tab groups", "Distribute windows"], trackingMode: .selectOne, target: nil, action: nil)
    private let note = NSTextField(wrappingLabelWithString: "")
    var onPreview: ((TabbedPreset?, TabbedPresetGrouping) -> Void)?
    private var previewRest: DispatchWorkItem?
    var onApply: ((TabbedPreset, TabbedPresetGrouping) -> Void)?
    var onCancel: (() -> Void)?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(current: TabbedPreset?, onGlass: Bool = true) {
        let ink = PopupGlass.labelColor(onGlass: onGlass)
        self.current = current
        selected = current
        super.init(frame: NSRect(x: 0, y: 0, width: 380, height: 380))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Layout Gallery for the whole display")
        func label(_ text: String, y: CGFloat, bold: Bool = false) {
            let label = NSTextField(labelWithString: text)
            label.font = bold ? .preferredFont(forTextStyle: .headline) : .systemFont(ofSize: 11)
            label.textColor = ink
            label.frame = NSRect(x: 20, y: y, width: 340, height: 20)
            addSubview(label)
        }
        label("Layout Gallery", y: 20, bold: true)
        let scope = NSTextField(labelWithString: "Applies to the whole display")
        scope.font = .systemFont(ofSize: 11)
        scope.textColor = ink
        scope.frame = NSRect(x: 40, y: 44, width: 320, height: 16)
        addSubview(scope)
        let display = NSImageView(image: NSImage(systemSymbolName: "display", accessibilityDescription: nil)!)
        display.frame = NSRect(x: 20, y: 44, width: 16, height: 16)
        addSubview(display)
        for (index, preset) in TabbedPreset.allCases.enumerated() {
            let button = TabbedLayoutChoiceButton(preset: preset, current: preset == current)
            button.ink = ink
            button.solid = !onGlass
            button.frame = NSRect(x: 20 + (index % 3) * 116, y: 72 + (index / 3) * 96, width: 108, height: 88)
            button.target = self
            button.action = #selector(choose(_:))
            button.onPreview = { [weak self] hovering in
                guard let self else { return }
                self.previewRest?.cancel()
                if hovering { self.onPreview?(preset, self.grouping); return }
                // The next choice is a few points away. Do not show the selected layout between the two.
                let rest = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { if let self { self.onPreview?(self.selected, self.grouping) } }
                }
                self.previewRest = rest
                DispatchQueue.main.asyncAfter(deadline: .now() + FloatingPanelStyle.hoverDuration, execute: rest)
            }
            button.onArrow = { [weak self] delta in
                guard let self else { return }
                let next = (index + delta + self.choices.count) % self.choices.count
                self.window?.makeFirstResponder(self.choices[next])
            }
            addSubview(button)
            choices.append(button)
        }
        groupingControl.frame = NSRect(x: 20, y: 268, width: 340, height: 24)
        groupingControl.target = self
        groupingControl.action = #selector(changeGrouping(_:))
        groupingControl.setAccessibilityLabel("Tab groups")
        addSubview(groupingControl)
        note.frame = NSRect(x: 20, y: 300, width: 340, height: 28)
        note.font = .systemFont(ofSize: 11)
        note.textColor = ink
        addSubview(note)
        let currentLabel = NSTextField(labelWithString: "✓ Current layout")
        currentLabel.font = .systemFont(ofSize: 11)
        currentLabel.textColor = ink
        currentLabel.frame = NSRect(x: 20, y: 340, width: 144, height: 16)
        addSubview(currentLabel)
        let height = OverlayButtonMetrics.height, gap = OverlayButtonMetrics.spacing
        let applyWidth = applyButton.intrinsicContentSize.width, cancelWidth = cancelButton.intrinsicContentSize.width
        let applyX = bounds.width - 20 - applyWidth
        applyButton.frame = NSRect(x: applyX, y: 336, width: applyWidth, height: height)
        cancelButton.frame = NSRect(x: applyX - gap - cancelWidth, y: 336, width: cancelWidth, height: height)
        (cancelButton as? OverlayButton)?.onGlass = onGlass
        cancelButton.target = self
        cancelButton.action = #selector(cancelAction)
        cancelButton.keyEquivalent = "\u{1b}"
        applyButton.keyEquivalent = "\r"
        applyButton.target = self
        applyButton.action = #selector(apply)
        addSubview(cancelButton)
        addSubview(applyButton)
        let controls: [NSView] = choices + [groupingControl, cancelButton, applyButton]
        for (index, control) in controls.enumerated() { control.nextKeyView = controls[(index + 1) % controls.count] }
        updateSelection()
    }

    required init?(coder: NSCoder) { nil }

    // No fill: the gallery's glass shows through, or its opaque fallback.

    @objc private func choose(_ sender: TabbedLayoutChoiceButton) { select(sender.preset) }
    func select(_ preset: TabbedPreset) {
        selected = preset
        updateSelection()
        onPreview?(preset, grouping)
    }

    @objc private func changeGrouping(_ sender: NSSegmentedControl) {
        setGrouping(sender.selectedSegment == 0 ? .keepTabGroups : .distributeWindows)
    }
    func setGrouping(_ policy: TabbedPresetGrouping) {
        grouping = policy
        updateSelection()
        onPreview?(selected, grouping)
    }

    private func updateSelection() {
        for button in choices {
            let state: NSControl.StateValue = button.preset == selected ? .on : .off
            if button.state != state { button.fadeNextDrawing() }
            button.state = state
            button.needsDisplay = true
        }
        groupingControl.selectedSegment = grouping == .keepTabGroups ? 0 : 1
        note.stringValue = grouping == .keepTabGroups
            ? "Each pane keeps its tabs. New panes start empty."
            : "Windows spread over the panes, one pane each first."
        // Distributing windows is useful on the current shape too.
        applyButton.isEnabled = selected != nil && (selected != current || grouping == .distributeWindows)
    }

    @objc func apply() {
        guard applyButton.isEnabled, let selected else { return }
        onApply?(selected, grouping)
    }
    @objc private func cancelAction() { onCancel?() }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

@MainActor
final class TabbedLayoutChoiceButton: NSButton {
    let preset: TabbedPreset
    let current: Bool
    private static let thumbnail = NSRect(x: 1, y: 1, width: 106, height: 66)
    static var currentBadgeColor: NSColor { PopupGlass.accentShade(for: .systemGreen) }
    var ink = PopupGlass.labelColor(onGlass: true)
    /// True when the gallery has no glass. The card then draws its opaque look.
    var solid = false { didSet { if solid != oldValue { needsDisplay = true } } }
    private(set) var hovering = false
    var onPreview: ((Bool) -> Void)?
    var onArrow: ((Int) -> Void)?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(preset: TabbedPreset, current: Bool) {
        self.preset = preset
        self.current = current
        super.init(frame: .zero)
        title = preset.title
        setButtonType(.toggle)
        isBordered = false
        wantsLayer = true
        setAccessibilityLabel(preset.title + (current ? ", current layout" : ""))
        toolTip = title
        focusRingType = .exterior
    }
    required init?(coder: NSCoder) { nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }
    func setHovering(_ value: Bool) {
        if hovering != value { fadeNextDrawing() }
        hovering = value
        needsDisplay = true
        onPreview?(value)
    }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onPreview?(true); needsDisplay = true }
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onPreview?(false); needsDisplay = true }
        return accepted
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: onArrow?(-1)
        case 124: onArrow?(1)
        case 125: onArrow?(3)
        case 126: onArrow?(-3)
        default: super.keyDown(with: event)
        }
    }
    override func drawFocusRingMask() { NSBezierPath.continuous(Self.thumbnail, radius: FloatingPanelStyle.cardRadius).fill() }
    override var focusRingMaskBounds: NSRect { bounds }
    override func draw(_ dirtyRect: NSRect) {
        let selected = state == .on
        let focused = window?.firstResponder === self
        let thumb = Self.thumbnail
        drawCard(thumb, radius: FloatingPanelStyle.cardRadius, hovered: hovering || focused, pressed: isHighlighted,
                 selected: selected, solid: solid)
        if focused && !selected {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let outline = NSBezierPath.continuous(thumb.insetBy(dx: 1, dy: 1), radius: FloatingPanelStyle.cardRadius - 1)
            outline.lineWidth = 2
            outline.stroke()
        }
        // The layout icon, 66 points, Regular, centred in the thumbnail. Its ink is centred
        // on the canvas, so the canvas is centred and not shifted by ink mass.
        let glyph = selected && solid ? NSColor.white : NSColor.labelColor.withAlphaComponent(selected ? 0.9 : 0.5)
        if let context = NSGraphicsContext.current?.cgContext {
            LayoutGlyph.layout(preset).stroke(
                in: context, origin: CGPoint(x: thumb.midX - 33, y: thumb.midY - 33), canvasSize: 66,
                color: glyph.cgColor, flipped: isFlipped)
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        (preset.title as NSString).draw(in: NSRect(x: 0, y: 72, width: 108, height: 16), withAttributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: selected ? .semibold : .regular),
            .foregroundColor: ink, .paragraphStyle: paragraph
        ])
        if current {
            Self.currentBadgeColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: 88, y: 6, width: 14, height: 14)).fill()
            NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [.white]))?
                .draw(in: NSRect(x: 90, y: 8, width: 10, height: 10), from: .zero,
                      operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}
