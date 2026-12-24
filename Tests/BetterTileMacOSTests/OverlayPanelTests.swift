import AppKit
import Testing
import BetterTileCore
@testable import BetterTileMacOS

/// AppKit asks `constrainFrameRect` when a panel is ordered in. These checks
/// never put a panel on screen.
@MainActor
struct OverlayPanelTests {
    private var screen: NSScreen? { NSScreen.screens.first { $0.visibleFrame.maxY < $0.frame.maxY } }

    @Test func overlayKeepsAFrameThatReachesIntoTheMenuBar() throws {
        guard let screen else { return }
        let top = CGRect(x: screen.frame.minX, y: screen.frame.midY, width: screen.frame.width / 2,
                         height: screen.frame.height / 2)
        let halo = top.insetBy(dx: -39, dy: -39)
        // The control shows the AppKit rule that this class replaces.
        let ordinary = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: true)
        ordinary.level = .normal
        #expect(ordinary.constrainFrameRect(halo, to: screen) != halo)
        for level in [NSWindow.Level.normal, .floating] {
            let panel = OverlayPanel()
            panel.level = level
            #expect(panel.constrainFrameRect(halo, to: screen) == halo)
            #expect(panel.constrainFrameRect(top, to: screen) == top)
        }
    }

    @Test func haloAndGlideUseTheUnconstrainedPanel() throws {
        let halo = FocusHaloController()
        halo.mainScreenFrame = { CGRect(x: 0, y: 0, width: 1600, height: 1000) }
        halo.orderAbove = { _, _ in }
        // A real window can have the number 7.
        halo.usesDisplayLink = false
        halo.liveWindow = { _ in nil }
        halo.show(.init(windowID: WindowID(rawValue: "a"), frame: BTRect(x: 0, y: 30, width: 800, height: 485),
                        windowNumber: 7, cornerRadius: 16))
        defer { halo.cancel() }
        #expect(halo.panel is OverlayPanel)
        #expect(halo.panel?.frame == CGRect(x: -39, y: 446, width: 878, height: 563))

        let screen = BTRect(x: 0, y: 0, width: 1600, height: 1000), window = BTRect(x: 0, y: 30, width: 800, height: 485)
        let shot = WindowPictureShot(display: 1, displayFrame: screen, region: screen, scale: 1,
                                     subjects: [7: .init(process: 1, frame: window)])
        let overlay = SpringMotionOverlay(
            picture: .init(pixelBuffer: pictureBuffer(shot.pixelSize), resolution: .full, shot: shot, frames: [7: window]),
            windows: [.init(id: WindowID(rawValue: "a"), number: 7, radius: 16)], targets: [WindowID(rawValue: "a"): window],
            display: .init(id: 1, frame: screen, scale: 1, maximumFramesPerSecond: 120), framesPerSecond: 120,
            mainScreenFrame: CGRect(x: 0, y: 0, width: 1600, height: 1000)
        )
        defer { overlay.close() }
        #expect(overlay.panel is OverlayPanel)
    }

}
