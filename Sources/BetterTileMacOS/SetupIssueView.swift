// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit

/// One terminal result, built from the last observation of each desktop.
/// A desktop problem need not mean that a particular app failed.
public struct SetupIssue: Sendable {
    let operation: SetupProgress.Operation
    let reason: String
    let missedApplications: [(bundleID: String?, name: String)]
    let details: ResultPillAction

    public init(operation: SetupProgress.Operation, reason: String,
                missedApplications: [(bundleID: String?, name: String)] = [], details: ResultPillAction) {
        self.operation = operation
        self.reason = reason
        self.missedApplications = missedApplications
        self.details = details
    }

    var title: String {
        if operation == .save { return "Save incomplete" }
        return missedApplications.isEmpty ? "Restore incomplete" : "Couldn’t restore every window"
    }

    var summary: String {
        guard !missedApplications.isEmpty else { return reason }
        let shown = missedApplications.prefix(5)
        let extra = missedApplications.count - shown.count
        let names = shown.map(\.name).joined(separator: " · ")
        return extra == 0 ? names : "\(names) · \(extra) more"
    }
}

/// Replaces the moving artwork inside the same nonactivating setup panel.
@MainActor final class SetupIssueView: NSView {
    private let symbol = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let summary = NSTextField(wrappingLabelWithString: "")
    private let icons = NSView()
    let strip: SetupApplicationStrip
    let details = ResultPillButton()
    let done = ResultPillButton()
    private let action: ResultPillAction
    private let dismiss: () -> Void

    init(_ issue: SetupIssue, loadIcon: SetupApplicationStrip.LoadIcon?, dismiss: @escaping () -> Void) {
        action = issue.details
        self.dismiss = dismiss
        strip = SetupApplicationStrip(load: loadIcon)
        super.init(frame: .zero)
        setAccessibilityElement(false)
        appearance = NSAppearance(named: .darkAqua)
        symbol.image = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: nil)
        symbol.symbolConfiguration = .init(pointSize: 40, weight: .medium)
        symbol.contentTintColor = .systemYellow
        addSubview(symbol)
        for label in [titleLabel, summary] {
            label.alignment = .center
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
        titleLabel.stringValue = issue.title
        titleLabel.textColor = .white
        summary.stringValue = issue.summary
        summary.maximumNumberOfLines = 2
        summary.textColor = NSColor.white.withAlphaComponent(0.92)
        summary.toolTip = issue.summary
        summary.font = .systemFont(ofSize: 14)
        icons.wantsLayer = true
        icons.setAccessibilityElement(false)
        icons.layer?.addSublayer(strip.layer)
        addSubview(icons)
        let apps = issue.missedApplications.compactMap(\.bundleID)
        strip.update(.init(operation: issue.operation, applications: apps), newDesktop: false, animated: false)
        for button in [details, done] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = #selector(choose(_:))
            addSubview(button)
        }
        details.title = action.title
        details.setAccessibilityLabel(action.accessibilityLabel)
        done.title = "Done"
    }

    required init?(coder: NSCoder) { nil }

    @objc private func choose(_ sender: NSButton) {
        dismiss()
        if sender === details { action.handler() }
    }

    override func layout() {
        super.layout()
        let large = bounds.width >= 520 && bounds.height >= 400
        let hasIcons = !strip.identifiers.isEmpty && bounds.height >= 266
        let x = floor(bounds.midX), y = floor(bounds.midY)
        let width = min(max(0, bounds.width - 36), 498)
        let offset: CGFloat = hasIcons ? (large ? 120 : 102) : 74
        titleLabel.font = .systemFont(ofSize: large ? 22 : 18, weight: .medium)
        symbol.frame = CGRect(x: x - 25, y: y + offset - 25, width: 50, height: 50)
        titleLabel.frame = CGRect(x: x - width / 2, y: y + offset - 62, width: width, height: 28)
        icons.isHidden = !hasIcons
        icons.frame = bounds
        let scale: CGFloat = large ? 1 : min(0.78, width / 456)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.layer.transform = CATransform3DMakeScale(scale, scale, 1)
        strip.layer.position = CGPoint(x: x, y: y + (large ? 6 : 4))
        CATransaction.commit()
        let top = y - (hasIcons ? (large ? 38 : 33) : 0)
        let height = min(40, summary.sizeThatFits(CGSize(width: width, height: 40)).height.rounded(.up))
        summary.frame = CGRect(x: x - width / 2, y: top - height, width: width, height: height)
        let buttons = max(6, top - height - (large ? 56 : 48))
        details.frame = CGRect(x: x - 98, y: buttons, width: 94, height: 32)
        done.frame = CGRect(x: x + 4, y: buttons, width: 94, height: 32)
    }
}
