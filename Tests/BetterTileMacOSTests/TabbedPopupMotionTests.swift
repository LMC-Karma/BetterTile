import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileMacOS

/// Ordered for real, so Core Animation runs, but far from every display. It reports a screen as if it were on one.
@MainActor private final class MotionPanel: TabbedChooserPanel {
    var keyRequests = 0
    var mouseChoices: [Bool] = []
    override var ignoresMouseEvents: Bool {
        get { super.ignoresMouseEvents }
        set { mouseChoices.append(newValue); super.ignoresMouseEvents = newValue }
    }
    override var screen: NSScreen? { NSScreen.screens.first }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func makeKey() { keyRequests += 1 }
    override func makeKeyAndOrderFront(_ sender: Any?) { keyRequests += 1; orderFrontRegardless() }

    static func make() -> MotionPanel {
        let panel = MotionPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        return panel
    }
}

@MainActor private func presenter(_ panel: MotionPanel, keyboard: Bool = false) -> TabbedChooserPresenter {
    if keyboard {
        panel.contentView?.wantsLayer = true
        return TabbedChooserPresenter(panel: panel, size: NSSize(width: 320, height: 420), takesKeyboard: true)
    }
    return TabbedChooserPresenter(content: NSView(), size: NSSize(width: 380, height: 380), surface: NSView(), panel: panel)
}

@MainActor private func open(_ presenter: TabbedChooserPresenter, at x: CGFloat = 60_300) {
    presenter.present(anchorFrame: NSRect(x: x, y: 700, width: 30, height: 30), paneFrame: nil,
                      screenFrame: NSRect(x: 60_000, y: 0, width: 1200, height: 800))
    CATransaction.flush()
}

@MainActor private func animation(_ panel: NSPanel, _ keyPath: String) -> CABasicAnimation? {
    guard let layer = panel.contentView?.layer else { return nil }
    return (layer.animationKeys() ?? []).compactMap { layer.animation(forKey: $0) as? CABasicAnimation }.last { $0.keyPath == keyPath }
}

private let animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

@Suite(.macOSTestApplication, .macOSUI, .serialized) @MainActor struct TabbedPopupMotionTests {
    @Test func reorderSpringNeverPassesItsTarget() {
        let spring = TabbedTabView.reorderSpring(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 240, y: 0))
        #expect(spring.initialVelocity == 0)
        let decay = spring.damping / (2 * spring.mass)
        let frequency = spring.stiffness / spring.mass
        #expect(decay * decay >= frequency, "An underdamped spring swings past its slot")
        // The remaining distance of a spring released at rest, as a share of the whole.
        let root = max(decay * decay - frequency, 0).squareRoot()
        func remaining(_ t: Double) -> Double {
            guard root > 0.000_1 else { return exp(-decay * t) * (1 + decay * t) }
            let slow = decay - root, fast = decay + root
            return (fast * exp(-slow * t) - slow * exp(-fast * t)) / (fast - slow)
        }
        var previous = 1.0
        for step in 1...600 {
            let now = remaining(Double(step) / 1200)
            #expect(now >= 0 && now <= previous)
            previous = now
        }
        #expect(remaining(0.25) < 0.02, "A reorder must still feel quick")
    }

    @Test(.enabled(if: animates, "Reduce Motion is on")) func closingAnOpeningPopupStartsFromWhatItShows() async throws {
        let panel = MotionPanel.make()
        defer { panel.close() }
        let popup = presenter(panel)
        open(popup)
        #expect(animation(panel, "transform")?.duration == 0.165)
        #expect(animation(panel, "opacity")?.duration == 0.12)
        try await Task.sleep(for: .milliseconds(50)) // real-time: Core Animation advances with the render clock
        let before = WorkspacePanelMotion.Pose(of: panel)
        popup.dismiss()
        let exit = try #require(animation(panel, "transform"))
        let start = try #require(exit.fromValue as? CATransform3D)
        let after = WorkspacePanelMotion.Pose(of: panel)
        #expect(start.m22 >= before.transform.m22 && start.m22 >= after.transform.m22 && start.m22 - after.transform.m22 < 0.01, "The exit starts at the shown size")
        #expect(exit.duration == WorkspacePanelMotion.exitDuration)
        let held = try #require(animation(panel, "opacity")?.fromValue as? Float)
        #expect(held >= before.contentOpacity && abs(held - after.contentOpacity) < 0.05)
    }

    /// macOS passes clicks on clear pixels to the window below until the property is set, even to its default.
    @Test func aPopupKeepsClicksOnItsClearGlass() {
        let panel = MotionPanel.make()
        defer { panel.close() }
        open(presenter(panel))
        #expect(panel.mouseChoices == [false])
    }

    @Test func aSpaceChangeRemovesALeavingPopupAtOnce() {
        let panel = MotionPanel.make()
        defer { panel.close() }
        let overlay = TabbedOverlayController(panelFactory: { MotionPanel.make() }, orderPanel: { _, _, _ in })
        defer { overlay.hide() }
        let popup = presenter(panel)
        open(popup)
        popup.dismiss()
        #expect(!popup.isPresented && panel.isVisible, "The exit plays")
        overlay.prepareForSpaceChange()
        #expect(!panel.isVisible)
    }

    @Test func onlyAPopupThatSearchesAsksForTheKeyboard() {
        for keyboard in [false, true] {
            let panel = MotionPanel.make()
            let popup = presenter(panel, keyboard: keyboard)
            let active = NSApp.isActive
            open(popup)
            #expect(panel.keyRequests == (keyboard ? 1 : 0))
            #expect(NSApp.isActive == active)
            popup.dismiss()
            TabbedChooserPresenter.finishLeaving()
            panel.close()
        }
    }
}
