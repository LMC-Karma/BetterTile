import AppKit
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

@Test(.macOSTestApplication, .macOSUI) @MainActor
func nonanimatedWireframesStartAtTheirDestination() throws {
    let screen = try #require(NSScreen.screens.first?.frame)
    let offscreen = (NSScreen.screens.map(\.frame.maxX).max() ?? 0) + 2048
    let id = WindowID(rawValue: "destination")
    let target = BTRect(x: offscreen, y: 240, width: 720, height: 540)
    let other = BTRect(x: offscreen + 40, y: 140, width: 400, height: 300)
    let placement = Placement(windowID: id, frame: target)
    let inset = BentoPreviewMetrics.motionPanelInset
    let destination = CoordinateConverter.toAppKit(target, mainScreenFrame: screen).insetBy(dx: inset, dy: inset)

    func check(baseline: BTRect?, reduceMotion: Bool, displaceOnOrder: Bool = false) {
        let panel = CountingWireframePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                           backing: .buffered, defer: true)
        let controller = PlacementWireframeController(
            capturePolicy: OverlayCapturePolicy(), reduceMotion: { reduceMotion }, panelFactory: { panel }
        )
        defer { controller.hide() }
        panel.displaceOnOrder = displaceOnOrder
        panel.frameWrites = 0
        panel.alphaWrites = 0
        controller.show([placement], baselineFrames: baseline.map { [id: $0] } ?? [:])
        #expect(panel.frameOnOrder == destination)
        #expect(panel.alphaOnOrder == 1)
        #expect(panel.frontOrders == 1)
        #expect(panel.alphaWrites == 1)
        #expect(panel.frameWrites == (displaceOnOrder ? 2 : 1))
        #expect(panel.frame == destination)
        #expect(panel.alphaValue == 1)
        #expect(panel.isVisible)
        #expect(panel.ignoresMouseEvents)
    }
    check(baseline: nil, reduceMotion: false)
    check(baseline: target, reduceMotion: false)
    check(baseline: other, reduceMotion: true)
    check(baseline: nil, reduceMotion: false, displaceOnOrder: true)
}

@MainActor private final class CountingWireframePanel: NSPanel {
    var displaceOnOrder = false
    var frameOnOrder: CGRect?
    var alphaOnOrder: CGFloat?
    var frameWrites = 0
    var frontOrders = 0
    var alphaWrites = 0
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        frameWrites += 1
        super.setFrame(frameRect, display: flag)
    }
    override func orderFrontRegardless() {
        frontOrders += 1
        frameOnOrder = frame
        alphaOnOrder = alphaValue
        withoutTestWindowAnimations(self) { super.orderFrontRegardless() }
        if displaceOnOrder { super.setFrame(frame.offsetBy(dx: 10, dy: 0), display: true) }
    }
    override var alphaValue: CGFloat { didSet { alphaWrites += 1 } }
}
