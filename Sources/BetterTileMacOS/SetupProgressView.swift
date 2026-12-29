// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore

/// The desktop being checked on this display. A tour may visit it more than
/// once, so the highlighted position never implies other desktops are done.
public struct SetupProgress: Equatable, Sendable {
    public enum Operation: Equatable, Sendable { case save, restore }

    public let operation: Operation
    public let desktop: Int?
    public let total: Int?
    public let workspaceName: String?

    /// Bundle identifiers already known to this desktop's Save or Restore step.
    public let applications: [String]
    public let activeApplication: String?
    /// Waiting for a new window can leave an app prompt behind the panel.
    /// Highlighting a window that is already moving does not imply a prompt.
    public let isOpeningApplication: Bool
    public let isWaitingForUser: Bool
    public let maySwitchDesktops: Bool
    public let canStopWithEscape: Bool

    public init(operation: Operation, desktop: Int? = nil, total: Int? = nil,
                workspaceName: String? = nil, applications: [String] = [], activeApplication: String? = nil,
                isOpeningApplication: Bool = false, isWaitingForUser: Bool = false, maySwitchDesktops: Bool = false,
                canStopWithEscape: Bool = true) {
        self.operation = operation
        var seen: Set<String> = []
        self.applications = applications.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        self.activeApplication = activeApplication.flatMap { active in
            applications.first { !$0.isEmpty && $0.caseInsensitiveCompare(active) == .orderedSame }
        }
        self.isOpeningApplication = isOpeningApplication && self.activeApplication != nil
        self.isWaitingForUser = isWaitingForUser
        self.maySwitchDesktops = maySwitchDesktops
        self.canStopWithEscape = canStopWithEscape
        if let desktop, let total, desktop > 0, desktop <= total {
            self.desktop = desktop
            self.total = total
            self.workspaceName = workspaceName.flatMap { $0.isEmpty || $0 == "Desktop \(desktop)" ? nil : $0 }
        } else {
            self.desktop = nil
            self.total = nil
            self.workspaceName = nil
        }
    }

    var title: String { operation == .save ? "Saving your setup" : "Restoring your setup" }

    /// The desktop announcement already supplies the number. Keep its display
    /// and workspace name, and leave explanations of delays intact.
    func status(_ step: String) -> String {
        guard let desktop, let total else { return step }
        let position = "Desktop \(desktop) of \(total)" + (workspaceName.map { " · " + $0 } ?? "")
        guard !step.isEmpty else { return position }
        let verb = operation == .save ? "Checking " : "Restoring "
        let suffix = "Desktop \(desktop)…"
        if step.hasPrefix(verb), step.hasSuffix(suffix) {
            let name = step.dropFirst(verb.count).dropLast(suffix.count)
            if name.isEmpty { return position }
            for separator in [" · ", " — "] where name.hasSuffix(separator) {
                var extra = String(name.dropLast(separator.count))
                if let workspaceName {
                    if extra == workspaceName { return position }
                    let suffix = " — " + workspaceName
                    if extra.hasSuffix(suffix) { extra.removeLast(suffix.count) }
                }
                return position + "\n" + extra
            }
        }
        return position + "\n" + step
    }

    /// Each marker needs enough width to remain distinct. The number still
    /// shows for longer lists and on a display with just one desktop.
    var showsMarkers: Bool { total.map { (2...16).contains($0) } == true }

    static var statusFont: NSFont { .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular) }
    static var detailFont: NSFont { .systemFont(ofSize: 11) }

    /// Keep the panel independent of the current text, icon count and desktop.
    static let cardSize = CGSize(width: 392, height: 300)
    static func fitsBackdrop(_ size: CGSize) -> Bool { size.width >= 520 && size.height >= 400 }

    static func fitsAppCard(in area: BTRect) -> Bool {
        area.size.width >= 448 && area.size.height >= 355
    }

    func frame(in area: BTRect, stalled: Bool = false) -> BTRect {
        let compact = isWaitingForUser || stalled || !Self.fitsAppCard(in: area)
        let size = compact ? CGSize(width: 328, height: 194) : Self.cardSize
        let y = isWaitingForUser || stalled ? area.minY + 18 : area.midY - size.height / 2
        return BTRect(x: floor(area.midX - size.width / 2), y: floor(y), width: size.width, height: size.height)
            .clamped(to: area)
    }
}

/// A single nonactivating panel follows the setup command across Spaces.
/// Core Animation turns the arrows independently of window reads on the main actor.
@MainActor
final class SetupProgressView: NSView {
    let titleLabel = NSTextField(labelWithString: "")
    let statusLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(labelWithString: "")
    let arrows = CAShapeLayer()
    private let artwork = NSView()
    private let track = CAShapeLayer()
    private let marker = CAShapeLayer()
    private var progress: SetupProgress?
    var operation: SetupProgress.Operation? { progress?.operation }
    private(set) var completed = false
    private(set) var issueView: SetupIssueView?
    private let loadIcon: SetupApplicationStrip.LoadIcon?
    private let reduceMotion: () -> Bool
    private static let turn = "SetupProgressTurn"
    private static let finish = "SetupProgressFinish"

    private var animateFinishPositions = false
    let strip: SetupApplicationStrip
    private let surface = OverlayGlassView()
    private let dimmer = NSView()
    private let backdrop = NSView()
    private(set) var showsBackdrop = false
    var fixedDuringTravel = false
    private var revealed = false
    private var detail = ""
    private let clock: BetterTileClock
    private var workArea = BTRect(x: 0, y: 0, width: 0, height: 0)
    private var displayFrame = CGRect.zero
    private var mainFrame = CGRect.zero
    private var placedFrame = CGRect.zero
    private var step = ""
    private var compactTimer: Task<Void, Never>?
    private var stalled = false
    private(set) var showsAppCard = false
    var requestFrame: ((CGRect, Bool) -> Void)?
    var overlayAppearance: OverlayAppearance {
        get { surface.overlayAppearance }
        set {
            guard newValue != surface.overlayAppearance else { return }
            surface.overlayAppearance = newValue
            refreshAppearance()
        }
    }

    init(clock: BetterTileClock, reduceMotion: @escaping () -> Bool,
         displayOptions: @escaping () -> PopupGlass.DisplayOptions, loadIcon: SetupApplicationStrip.LoadIcon?) {
        self.reduceMotion = reduceMotion
        self.clock = clock
        self.loadIcon = loadIcon
        strip = SetupApplicationStrip(load: loadIcon)
        super.init(frame: .zero)
        setAccessibilityElement(false)
        wantsLayer = true
        surface.displayOptions = displayOptions
        surface.cornerRadius = 27
        surface.hasLitRim = true
        addSubview(surface)
        // Only the smaller card needs local glass.
        let navy = NSColor(srgbRed: 0.025, green: 0.065, blue: 0.15, alpha: 1)
        let shade = CAGradientLayer()
        shade.type = .radial
        shade.cornerRadius = surface.cornerRadius
        shade.cornerCurve = .continuous
        shade.colors = [0.66, 0.58, 0.42].map { navy.withAlphaComponent($0).cgColor }
        shade.locations = [0, 0.47, 1]
        shade.startPoint = CGPoint(x: 0.5, y: 0.5)
        shade.endPoint = CGPoint(x: 1.12, y: 1.4)
        dimmer.layer = shade
        dimmer.wantsLayer = true
        dimmer.setAccessibilityElement(false)
        dimmer.isHidden = true
        addSubview(dimmer)
        backdrop.wantsLayer = true
        backdrop.layer?.backgroundColor = NSColor(srgbRed: 0.065, green: 0.1, blue: 0.2, alpha: 1).cgColor
        backdrop.layer?.contents = SetupBackdrop.image
        backdrop.layer?.cornerRadius = 16
        backdrop.layer?.cornerCurve = .continuous
        backdrop.layer?.masksToBounds = true
        backdrop.layer?.borderWidth = 0.8
        backdrop.layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        backdrop.layer?.contentsGravity = .resize
        backdrop.autoresizingMask = [.width, .height]
        backdrop.setAccessibilityElement(false)
        backdrop.isHidden = true
        addSubview(backdrop)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refreshAppearance),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        statusLabel.font = SetupProgress.statusFont
        detailLabel.font = SetupProgress.detailFont
        for field in [titleLabel, statusLabel, detailLabel] {
            field.alignment = .center
            field.lineBreakMode = .byTruncatingMiddle
            addSubview(field)
        }
        statusLabel.usesSingleLineMode = false
        statusLabel.maximumNumberOfLines = 2
        arrows.bounds = CGRect(x: 0, y: 0, width: 48, height: 48)
        arrows.path = Self.symbol(checkmark: false)
        arrows.fillColor = nil
        arrows.lineWidth = 4.2
        arrows.lineCap = .round
        arrows.lineJoin = .round
        // AppKit can insert its backing layers above the view's own sublayers.
        // Put the symbols in their own foreground view, above the glass plate.
        artwork.wantsLayer = true
        artwork.setAccessibilityElement(false)
        addSubview(artwork)
        artwork.layer?.addSublayer(strip.layer)
        for shape in [arrows, track, marker] { artwork.layer?.addSublayer(shape) }
    }

    required init?(coder: NSCoder) { nil }

    /// Matching path elements let Core Animation straighten each arc into
    /// one leg of the check, drawing the head back into its tip.
    private static func symbol(checkmark: Bool) -> CGPath {
        let path = CGMutablePath()
        for first in [true, false] {
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                first ? CGPoint(x: x, y: y) : CGPoint(x: 48 - x, y: 48 - y)
            }
            let joint = CGPoint(x: 19, y: 13)
            let tip = checkmark ? (first ? CGPoint(x: 8, y: 24) : CGPoint(x: 40, y: 35)) : point(8.5, 31)
            path.move(to: checkmark ? joint : point(40.5, 28))
            path.addCurve(to: tip, control1: checkmark ? joint : point(36.6, 43.8),
                          control2: checkmark ? tip : point(15.1, 45.7))
            path.move(to: checkmark ? tip : point(8.5, 41))
            path.addLine(to: tip)
            path.addLine(to: checkmark ? tip : point(18.5, 31))
        }
        return path
    }

    // The first click uncovers the user's windows. It must never fall
    // through an opaque backdrop to a control that the user cannot see.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let issueView, let target = super.hitTest(point), target.isDescendant(of: issueView), target is NSButton {
            return target
        }
        return showsBackdrop ? self : nil
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { showsBackdrop }
    override func mouseDown(with event: NSEvent) { revealWindows() }
    override func rightMouseDown(with event: NSEvent) { revealWindows() }
    override func otherMouseDown(with event: NSEvent) { revealWindows() }

    func revealWindows() {
        guard showsBackdrop else { return }
        revealed = true
        refreshAppearance()
    }
    override func viewDidChangeEffectiveAppearance() { refreshAppearance() }

    /// Desktop travel can start in this same turn. The backdrop must
    /// cover the first frame even while the text and artwork fade in.
    func fadeInContents() {
        guard showsBackdrop, !reduceMotion() else { return }
        for view in [artwork, titleLabel, statusLabel, detailLabel] {
            if let layer = view.layer {
                SetupApplicationStrip.animate(layer, "opacity", from: 0, duration: 0.18)
            }
        }
    }

    func update(_ setup: SetupProgress, step: String, detail: String, work: BTRect, main: CGRect, display: BTRect? = nil) {
        if completed || issueView != nil || setup.operation != progress?.operation {
            stop()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            arrows.path = Self.symbol(checkmark: false)
            CATransaction.commit()
            statusLabel.lineBreakMode = .byTruncatingMiddle
            detailLabel.isHidden = false
        }
        let moved = !workArea.contains(work.center) || main != mainFrame
        if moved {
            placedFrame = .zero
            strip.clear()
        }
        let anotherDesktop = !moved && progress?.desktop != nil && progress?.desktop != setup.desktop
        if moved || progress != setup || self.step != step {
            stalled = false
            compactTimer?.cancel()
            compactTimer = nil
        }
        if showsBackdrop && (setup.isWaitingForUser || !setup.canStopWithEscape) { revealed = true }
        progress = setup
        workArea = work
        displayFrame = CoordinateConverter.toAppKit(display ?? work, mainScreenFrame: main)
        mainFrame = main
        self.step = step
        titleLabel.stringValue = setup.title
        self.detail = detail
        refreshPresentation(newDesktop: anotherDesktop)
    }

    func show(_ issue: SetupIssue, dismiss: @escaping () -> Void) -> Bool {
        guard let progress, progress.operation == issue.operation, !completed else { return false }
        compactTimer?.cancel()
        compactTimer = nil
        stopMotion()
        strip.clear()
        issueView?.removeFromSuperview()
        let content = SetupIssueView(issue, loadIcon: loadIcon, dismiss: dismiss)
        issueView = content
        addSubview(content)
        for view in [titleLabel, statusLabel, detailLabel, artwork] { view.isHidden = true }
        // The command's Escape handler has stopped. Keep the missed apps and
        // Details visible without obscuring the window that receives typing.
        revealed = true
        stalled = false
        self.progress = .init(operation: progress.operation)
        refreshAppearance()
        return true
    }

    func stop() {
        issueView?.strip.clear()
        issueView?.removeFromSuperview()
        issueView = nil
        for view in [titleLabel, statusLabel, detailLabel, artwork] { view.isHidden = false }
        compactTimer?.cancel()
        compactTimer = nil
        stalled = false
        progress = nil
        revealed = false
        placedFrame = .zero
        completed = false
        stopMotion()
        strip.clear()
    }

    private func stopMotion() {
        animateFinishPositions = false
        arrows.removeAllAnimations()
        track.removeAllAnimations()
        titleLabel.layer?.removeAnimation(forKey: "position.y")
        statusLabel.layer?.removeAnimation(forKey: "position.y")
        strip.stopAnimations()
    }

    /// Keep the same field through the first lookup, desktop visits and
    /// trip back. A fast result with no progress step only needs the card.
    private func updateCard(_ setup: SetupProgress, newDesktop: Bool) {
        let card = CoordinateConverter.toAppKit(setup.frame(in: workArea, stalled: stalled), mainScreenFrame: mainFrame)
        let work = CoordinateConverter.toAppKit(workArea, mainScreenFrame: mainFrame)
        let wide = card.size == SetupProgress.cardSize
        // A public all-Spaces panel still slides with the desktop. Use the
        // smaller card throughout travel if the panel could not be pinned.
        let canCover = setup.canStopWithEscape && (!setup.maySwitchDesktops || fixedDuringTravel)
        let cover = canCover && wide && !step.isEmpty && !revealed && SetupProgress.fitsBackdrop(displayFrame.size)
            && PopupGlass.showsGlass(overlayAppearance, options: surface.displayOptions())
        if wide != showsAppCard || cover != showsBackdrop {
            showsAppCard = wide
            showsBackdrop = cover
            surface.isHidden = cover
            dimmer.isHidden = !wide || cover
            backdrop.isHidden = !cover
            surface.appearance = wide ? NSAppearance(named: .darkAqua) : nil
            titleLabel.font = .systemFont(ofSize: cover ? 22 : wide ? 19 : 15, weight: cover ? .medium : .semibold)
            statusLabel.font = wide ? .monospacedDigitSystemFont(ofSize: cover ? 14 : 13.5, weight: .medium) : SetupProgress.statusFont
            detailLabel.font = wide ? .systemFont(ofSize: 12) : SetupProgress.detailFont
        }
        if !completed && issueView == nil {
            detailLabel.stringValue = detail
            let status = setup.status(step)
            var lines = status.components(separatedBy: "\n")
            if wide, !setup.applications.isEmpty, lines.count == 1 {
                let count = setup.applications.count
                lines.append(count == 1 ? "1 app" : "\(count) apps")
            }
            statusLabel.stringValue = lines.joined(separator: "\n")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !wide || setup.applications.isEmpty {
            strip.clear()
        } else if !completed {
            strip.update(setup, newDesktop: newDesktop, animated: !reduceMotion())
        }
        CATransaction.commit()
        // The full display stays constant even if the menu bar or Dock moves.
        let preferred = cover ? displayFrame : card
        if placedFrame != preferred && (cover || !wide || placedFrame.size != preferred.size || !work.contains(placedFrame)) {
            placedFrame = preferred
            requestFrame?(preferred, cover)
        }
        needsLayout = true
        // A launch can hide an app's own prompt. Also retire an unchanged
        // full-screen layer if progress stops. Neither timer cancels the command.
        if !wide || completed || issueView != nil || !(setup.isOpeningApplication || (cover && fixedDuringTravel)) {
            compactTimer?.cancel()
            compactTimer = nil
        } else if compactTimer == nil {
            let limit = Duration.seconds(setup.isOpeningApplication ? 2 : 8)
            compactTimer = Task { @MainActor [weak self, clock] in
                guard (try? await clock.sleep(for: limit)) != nil, !Task.isCancelled, let self else { return }
                if showsBackdrop { revealed = true }
                stalled = true
                refreshAppearance()
            }
        }
    }

    /// Stay on the same display and finish the turn from the angle on screen.
    /// A different command's result must never complete this one.
    func complete(_ operation: SetupProgress.Operation, message: String) -> Bool {
        guard !completed, issueView == nil, progress?.operation == operation else { return false }
        let rotation = arrows.presentation()?.transform ?? CATransform3DIdentity
        let originalColor = arrows.strokeColor
        let phase = atan2(rotation.m12, rotation.m11).truncatingRemainder(dividingBy: .pi)
        let title = operation == .save ? "Setup saved" : "Setup restored"
        let prefix = operation == .save ? title + ". " : title + " on "
        var summary = message.hasPrefix(prefix) ? String(message.dropFirst(prefix.count)) : message
        // Keep each count and its noun together in a narrow panel.
        let counts = summary.components(separatedBy: " · ")
        if counts.count == 3 { summary = counts[0] + "\n" + counts[1...].joined(separator: " · ") }
        titleLabel.stringValue = title
        statusLabel.stringValue = summary == title || summary == title + "." ? "" : summary
        statusLabel.lineBreakMode = .byWordWrapping
        detailLabel.isHidden = true
        completed = true
        let before = Self.symbol(checkmark: false), after = Self.symbol(checkmark: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arrows.removeAnimation(forKey: Self.turn)
        arrows.path = after
        animateFinishPositions = showsAppCard && !reduceMotion() && arrows.position != .zero
        strip.finish(animated: animateFinishPositions)
        refreshAppearance()
        needsLayout = true
        CATransaction.commit()
        guard !reduceMotion() else { return true }

        // The two arrows have half-turn symmetry. Continue to the next
        // upright position without snapping to the start of a revolution.
        let coast = CABasicAnimation(keyPath: "transform.rotation.z")
        coast.fromValue = phase > 0.16 ? phase - .pi : phase
        coast.toValue = 0
        coast.duration = 0.24
        coast.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let morph = CAKeyframeAnimation(keyPath: "path")
        morph.values = [before, before, after]
        morph.keyTimes = [0, 0.31, 1]
        morph.timingFunctions = [.init(name: .linear), .init(name: .easeInEaseOut)]
        morph.duration = 0.52
        let color = CABasicAnimation(keyPath: "strokeColor")
        color.fromValue = originalColor
        color.toValue = arrows.strokeColor
        color.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        color.duration = morph.duration
        let settle = CAKeyframeAnimation(keyPath: "transform.scale")
        settle.values = [1, 1, 1.065, 1]
        settle.keyTimes = [0, 0.59, 0.8, 1]
        settle.duration = 0.65
        let animation = CAAnimationGroup()
        animation.animations = [coast, morph, color, settle]
        animation.duration = 0.65
        arrows.add(animation, forKey: Self.finish)
        return true
    }

    @objc private func refreshAppearance() { refreshPresentation(newDesktop: false) }

    private func refreshPresentation(newDesktop: Bool) {
        guard let progress else { return }
        updateCard(progress, newDesktop: newDesktop)
        guard issueView == nil else { return }
        let showsGlass = surface.showsGlass
        titleLabel.textColor = showsAppCard ? .white : PopupGlass.labelColor(onGlass: showsGlass)
        statusLabel.textColor = showsAppCard ? NSColor.white.withAlphaComponent(0.94) : titleLabel.textColor
        detailLabel.textColor = showsAppCard ? NSColor.white.withAlphaComponent(0.86) : showsGlass ? titleLabel.textColor : .secondaryLabelColor
        if showsBackdrop, !completed {
            // The upper line identifies the workspace. The second line is
            // the live action, such as “Opening Messages…”.
            let text = statusLabel.stringValue
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingMiddle
            paragraph.minimumLineHeight = 21
            paragraph.maximumLineHeight = 21
            let label = NSMutableAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.96), .paragraphStyle: paragraph
            ])
            let split = (text as NSString).range(of: "\n")
            if split.location != NSNotFound {
                let start = NSMaxRange(split)
                label.addAttributes([.font: NSFont.systemFont(ofSize: 13),
                                     .foregroundColor: NSColor(srgbRed: 0.88, green: 0.92, blue: 0.98, alpha: 1)],
                                    range: NSRange(location: start, length: label.length - start))
            }
            statusLabel.attributedStringValue = label
        }
        let dark = showsAppCard || effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let color: NSColor = switch (completed ? SetupProgress.Operation.save : progress.operation, dark) {
        case (.save, true): .init(srgbRed: 0.4, green: 0.94, blue: 0.78, alpha: 1)
        case (.save, false): .init(srgbRed: 0.02, green: 0.46, blue: 0.37, alpha: 1)
        case (.restore, true): .init(srgbRed: 0.44, green: 0.84, blue: 1, alpha: 1)
        case (.restore, false): .init(srgbRed: 0, green: 0.39, blue: 0.8, alpha: 1)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arrows.strokeColor = color.cgColor
        arrows.shadowColor = color.cgColor
        arrows.shadowOffset = .zero
        arrows.shadowRadius = 9
        arrows.shadowOpacity = showsBackdrop ? 0.28 : 0
        marker.fillColor = color.cgColor
        track.fillColor = completed ? color.withAlphaComponent(0.8).cgColor
            : (dark ? NSColor.white : .black).withAlphaComponent(dark ? 0.16 : 0.12).cgColor
        CATransaction.commit()
        if reduceMotion() {
            stopMotion()
        } else if !completed, arrows.animation(forKey: Self.turn) == nil {
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = Double.pi * 2
            turn.duration = 1.65
            turn.repeatCount = .infinity
            turn.timingFunction = CAMediaTimingFunction(name: .linear)
            arrows.add(turn, forKey: Self.turn)
        }
    }

    override func layout() {
        super.layout()
        guard let progress else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let width = max(0, bounds.width - 28)
        let top = bounds.maxY
        if !showsBackdrop {
            surface.frame = bounds
            dimmer.frame = bounds
        }
        backdrop.frame = bounds
        if let issueView {
            issueView.frame = bounds
            return
        }
        artwork.frame = bounds
        track.frame = bounds
        marker.frame = bounds
        let lines: CGFloat = completed || statusLabel.stringValue.contains("\n") ? 2 : 1
        let markerY: CGFloat
        if showsAppCard {
            let mid = floor(bounds.midY)
            let titleY = completed ? mid - 15 : mid + (showsBackdrop ? 61 : 45)
            let oldArrowY = arrows.position.y
            let oldTitleY = titleLabel.layer?.position.y
            let oldStatusY = statusLabel.layer?.position.y
            let statusY = completed ? mid - 60 : mid - (showsBackdrop ? 102 : 79)
            let offset: CGFloat = showsBackdrop ? 65 : 56
            arrows.position = CGPoint(x: bounds.midX, y: titleY + offset)
            titleLabel.frame = NSRect(x: 14, y: titleY, width: width, height: showsBackdrop ? 29 : 26)
            let scale: CGFloat = showsBackdrop ? 1 : 0.76
            strip.layer.transform = CATransform3DMakeScale(scale, scale, 1)
            strip.layer.position = CGPoint(x: bounds.midX, y: mid - (showsBackdrop ? 20 : 11))
            statusLabel.frame = NSRect(x: 14, y: statusY, width: width, height: showsBackdrop ? 42 : 38)
            markerY = mid - (completed ? 82 : showsBackdrop ? 122 : 95)
            detailLabel.frame = NSRect(x: 14, y: markerY - 32, width: width, height: 18)
            if animateFinishPositions {
                // Fade the app rows before the title moves through them.
                let delay = strip.identifiers.isEmpty ? 0.0 : 0.16
                SetupApplicationStrip.animate(arrows, "position.y", from: oldArrowY, duration: 0.41, delay: delay)
                if let layer = titleLabel.layer, let oldTitleY {
                    SetupApplicationStrip.animate(layer, "position.y", from: oldTitleY, duration: 0.41, delay: delay)
                }
                if let layer = statusLabel.layer, let oldStatusY {
                    SetupApplicationStrip.animate(layer, "position.y", from: oldStatusY, duration: 0.41, delay: delay)
                }
                SetupApplicationStrip.animate(track, "opacity", from: 0, duration: 0.41)
            }
        } else {
            arrows.position = CGPoint(x: bounds.midX, y: top - 41)
            titleLabel.frame = NSRect(x: 14, y: top - 92, width: width, height: 20)
            statusLabel.frame = NSRect(x: 14, y: top - 95 - 17 * lines, width: width, height: 17 * lines)
            detailLabel.frame = NSRect(x: 14, y: 14, width: width, height: 16)
            markerY = completed ? 26 : 42
        }
        animateFinishPositions = false
        guard progress.showsMarkers, let total = progress.total, let desktop = progress.desktop else {
            track.path = nil
            marker.path = nil
            return
        }
        let span = min(152, width)
        let gap: CGFloat = 4
        let segment = (span + gap) / CGFloat(total) - gap
        let path = CGMutablePath()
        marker.path = nil
        for index in 0..<total where segment > 0 {
            let x = bounds.midX - span / 2 + CGFloat(index) * (segment + gap)
            let tile = CGRect(x: x, y: markerY, width: segment, height: showsAppCard ? 4 : 6)
            let part = CGPath(roundedRect: tile, cornerWidth: 2, cornerHeight: 2, transform: nil)
            if !completed && index + 1 == desktop { marker.path = part } else { path.addPath(part) }
        }
        track.path = path
    }
}
