import AppKit
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func unchangedWireframesPreserveTheirInFlightPresentation(initialReduceMotion: Bool) throws {
    var panels: [CountingWireframePanel] = []
    var reduceMotion = initialReduceMotion
    let controller = PlacementWireframeController(capturePolicy: OverlayCapturePolicy(), reduceMotion: { reduceMotion }) {
        let panel = CountingWireframePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                           backing: .buffered, defer: true)
        panels.append(panel)
        return panel
    }
    defer { controller.hide() }
    let id = WindowID(rawValue: "wireframe")
    let offscreen = (NSScreen.screens.map(\.frame.maxX).max() ?? 0) + 2048
    var placement = Placement(windowID: id, frame: BTRect(x: offscreen, y: 200, width: 600, height: 400))
    let origin = BTRect(x: offscreen + 500, y: 500, width: 400, height: 300)
    controller.show([placement], baselineFrames: [id: origin])
    let panel = try #require(panels.first)
    if !initialReduceMotion {
        let screen = try #require(NSScreen.screens.first?.frame)
        let inset = BentoPreviewMetrics.motionPanelInset
        let start = CoordinateConverter.toAppKit(origin, mainScreenFrame: screen).insetBy(dx: inset, dy: inset)
        #expect(panel.frameOnOrder == start)
        #expect(panel.alphaOnOrder == 0.58)
    }
    let frameWrites = panel.frameWrites, orders = panel.frontOrders, alphaWrites = panel.alphaWrites
    // No run-loop yield: every repeated presentation arrives while the first
    // animation is still in flight, including a changed origin for the same target.
    for _ in 0..<5 { controller.show([placement], baselineFrames: [id: BTRect(x: offscreen, y: 0, width: 400, height: 300)]) }
    #expect(panels.count == 1)
    #expect(panel.frameWrites == frameWrites)
    #expect(panel.frontOrders == orders)
    #expect(panel.alphaWrites == alphaWrites)
    if !initialReduceMotion {
        reduceMotion = true
        controller.show([placement], baselineFrames: [id: origin])
        #expect(panel.frameWrites > frameWrites && panel.alphaWrites > alphaWrites)
        #expect(panel.frontOrders == orders)
        let settledWrites = panel.frameWrites
        controller.show([placement], baselineFrames: [id: origin])
        #expect(panel.frameWrites == settledWrites)
    }

    placement.frame.origin.x += 100
    controller.show([placement], baselineFrames: [id: origin])
    #expect(panels.count == 1)
    #expect(panel.frameWrites > frameWrites && panel.frontOrders > orders && panel.alphaWrites > alphaWrites)

    controller.show([])
    #expect(!panel.isVisible)
    controller.show([placement], baselineFrames: [id: origin])
    #expect(panels.count == 2 && panels[1].isVisible)
    controller.hide()
    #expect(!panels[1].isVisible)
    controller.show([placement], baselineFrames: [id: origin])
    #expect(panels.count == 3 && panels[2].isVisible)
}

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
