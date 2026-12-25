import AppKit
import BetterTileCore
import Testing
@testable import BetterTileMacOS

/// Ordered for real, so Core Animation runs, but far from every display.
@MainActor private final class PreviewPanel: NSPanel {
    override var screen: NSScreen? { NSScreen.screens.first }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    var panes: [PlacementWireframeView] { (contentView?.subviews ?? []).compactMap { $0 as? PlacementWireframeView } }
}

@MainActor private extension NSView {
    var fade: CABasicAnimation? { layer?.animation(forKey: TabbedGalleryPreview.fadeKey) as? CABasicAnimation }
    var shownOpacity: Float? { layer?.presentation()?.opacity }
}

@MainActor private final class Panels {
    var made: [PreviewPanel] = []
    func make() -> NSPanel {
        let panel = PreviewPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        made.append(panel)
        return panel
    }
    func close() { made.forEach { $0.close() } }
}

private let display = BTRect(x: 60_000, y: 0, width: 800, height: 600)
private let left = BTRect(x: 60_000, y: 0, width: 400, height: 600)
private let right = BTRect(x: 60_400, y: 0, width: 400, height: 600)
private let top = BTRect(x: 60_400, y: 0, width: 400, height: 300)

@MainActor private func wait(_ condition: () -> Bool) async throws -> Bool {
    for _ in 0..<1000 where !condition() {
        try await Task.sleep(for: .milliseconds(10)) // real-time: Core Animation advances with the render clock
        CATransaction.flush() // `presentation()` keeps its time until the next transaction
    }
    return condition()
}

@Suite(.macOSTestApplication, .macOSUI, .serialized) @MainActor struct TabbedGalleryPreviewTests {

    @Test(arguments: [true, false]) func aSpaceChangeOrAHiddenOverlayRemovesThePreviewAtOnce(hides: Bool) throws {
        let panels = Panels()
        defer { panels.close() }
        let overlay = TabbedOverlayController(panelFactory: panels.make, orderPanel: { _, _, _ in })
        defer { overlay.hide() }
        overlay.refresh(state: TabbedLayoutState(preset: .columns), bounds: BTRect(x: 60_000, y: 0, width: 1000, height: 800), windows: [])
        overlay.makeLayoutGallery().content.select(.grid)
        let panel = try #require(panels.made.last)
        #expect(panel.isVisible && panel.panes.count == 4)
        if hides { overlay.hide() } else { overlay.prepareForSpaceChange() }
        #expect(!panel.isVisible && panel.panes.isEmpty)
    }

}
