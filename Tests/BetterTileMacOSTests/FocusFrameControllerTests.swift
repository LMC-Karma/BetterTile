import AppKit
import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileMacOS

@MainActor private final class Desk {
    let clock = ManualClock()
    let controller: FocusFrameController
    var orders: [(panel: NSPanel, mode: NSWindow.OrderingMode, number: Int)] = []
    var live: [Int: FocusHaloController.LiveWindow] = [:]
    var now: CFTimeInterval = 100
    var away: Set<ObjectIdentifier> = []
    var screens = [
        FocusFrameController.Screen(id: 1, frame: CGRect(x: 0, y: 0, width: 1000, height: 800),
                                    usable: CGRect(x: 0, y: 0, width: 1000, height: 770), scale: 2),
        FocusFrameController.Screen(id: 2, frame: CGRect(x: 1000, y: 0, width: 1000, height: 800),
                                    usable: CGRect(x: 1000, y: 0, width: 1000, height: 770), scale: 2),
    ]

    init(_ effects: FocusEffects) {
        controller = FocusFrameController(clock: clock.clock)
        controller.mainScreenFrame = { CGRect(x: 0, y: 0, width: 1000, height: 800) }
        controller.screens = { [unowned self] in screens }
        controller.order = { [unowned self] in orders.append(($0, $1, $2)) }
        controller.isOnCurrentDesktop = { [unowned self] in !away.contains(ObjectIdentifier($0)) }
        controller.liveWindow = { [unowned self] in live[$0] }
        controller.isAbove = { _, _ in false }
        controller.time = { [unowned self] in now }
        controller.usesDisplayLink = false
        controller.effects = effects
    }

    func show(_ number: Int, _ frame: BTRect) {
        live[number] = .init(frame: frame, isOnScreen: true)
        controller.show(FocusHaloTarget(windowID: WindowID(rawValue: "w\(number)"), frame: frame,
                                        windowNumber: number, cornerRadius: 16))
    }
}

@MainActor
@Suite(.macOSTestApplication) struct FocusFrameControllerTests {
    private let open = BTRect(x: 100, y: 100, width: 400, height: 300)

    @Test func theBorderGoesAboveTheWindowAndTheDimmingBelowIt() throws {
        let desk = Desk(FocusEffects(border: .medium, dimming: .medium))
        desk.show(7, open)
        let border = try #require(desk.controller.borderPanel)
        #expect(desk.orders.filter { $0.mode == .above }.map(\.number) == [7])
        #expect(desk.orders.first { $0.mode == .above }?.panel === border)
        #expect(desk.orders.filter { $0.mode == .below }.map(\.number) == [7, 7])
        #expect(desk.controller.dims.count == 2)
        for panel in desk.controller.dims.values + [border] {
            #expect(panel.ignoresMouseEvents && !panel.canBecomeKey && panel.sharingType == .none)
        }
        // Half a point covers the window's edge; the rest is outside.
        #expect(border.frame == CGRect(x: 96, y: 800 - 400 - 4, width: 408, height: 308))
        let ring = try #require(desk.controller.borderLayer?.sublayers?.first)
        #expect(ring.frame == CGRect(x: 0.5, y: 0.5, width: 407, height: 307))
        #expect(ring.borderWidth == 4 && ring.cornerRadius == 19.5)
        desk.controller.hide()
        #expect(desk.controller.borderPanel == nil && desk.controller.dims.isEmpty && border.contentView == nil)
    }

    @Test func briefDimmingFadesOutAndARepeatStartsItsTimeAgain() async throws {
        let desk = Desk(FocusEffects(border: .thin, dimming: .medium, dimsBriefly: true))
        desk.show(7, open)
        #expect(desk.controller.dims.isEmpty && desk.controller.dimming(on: 1) == 0)
        var opened = 0, fade: Double?
        desk.controller.dimmingOpened = { opened += 1 }
        desk.controller.pictureOrderChanged = { fade = desk.controller.dimmingFade; return true }
        desk.controller.dimBriefly()
        let panel = try #require(desk.controller.dims[1]), shade = try #require(panel.contentView?.layer?.sublayers?.first)
        #expect(desk.controller.dims.count == 2 && opened == 1 && desk.controller.dimming(on: 1) == 0.3)
        #expect(shade.animation(forKey: "opacity") != nil, "It fades in")
        await desk.clock.waitForSleepers(count: 1)
        desk.clock.advance(by: .seconds(FocusFrameController.briefTime - 0.1))
        // Another action. The same dimming stays, behind the new window.
        let first = try #require(desk.controller.brief)
        desk.show(8, open)
        desk.controller.dimBriefly()
        await desk.clock.drain(first)
        #expect(desk.controller.dims[1] === panel && opened == 1 && desk.orders.last { $0.mode == .below }?.number == 8)
        let second = try #require(desk.controller.brief)
        await desk.clock.waitForSleepers(count: 1)
        desk.clock.advance(by: .seconds(FocusFrameController.briefTime))
        await desk.clock.drain(second)
        #expect(desk.controller.dims.isEmpty && desk.controller.brief == nil && fade == FocusFrameController.briefFade)
        #expect(shade.opacity == 0 && shade.animation(forKey: "opacity")?.duration == FocusFrameController.briefFade)
        #expect(panel.contentView != nil && desk.controller.borderPanel != nil && desk.controller.isFollowing)
        await desk.clock.waitForSleepers(count: 1)
        desk.clock.advance(by: .seconds(1))
        for _ in 0..<1_000 where panel.contentView != nil { await Task.yield() }
        #expect(panel.contentView == nil)
        // A late read of the focus brings nothing back.
        desk.show(8, open)
        #expect(desk.controller.dims.isEmpty)
    }

    @Test func theBorderFollowsAWindowUntilItRests() throws {
        let desk = Desk(FocusEffects(border: .thin))
        desk.show(7, open)
        let panel = try #require(desk.controller.borderPanel)
        let before = panel.frame
        desk.live[7]?.frame = open.insetBy(dx: 20, dy: 10)
        desk.controller.followWindow()
        #expect(panel.frame == before.insetBy(dx: 20, dy: 10))
        desk.now += FocusFrameController.quietTime / 2
        desk.controller.followWindow()
        #expect(desk.controller.isFollowing)
        desk.now += FocusFrameController.quietTime
        desk.controller.followWindow()
        #expect(!desk.controller.isFollowing)
        desk.live[7] = nil
        desk.controller.followWindow()
        #expect(desk.controller.borderPanel == nil && desk.controller.target == nil)
    }

    /// Next Display moves the window and keeps the focus.
    @Test func theDimmingGoesToTheDisplayOfAMovedWindow() {
        let desk = Desk(FocusEffects(border: .thin, dimming: .light, dimsOtherDisplays: false))
        desk.show(7, open)
        #expect(Set(desk.controller.dims.keys) == [1])
        desk.live[7]?.frame = BTRect(x: 1100, y: 100, width: 400, height: 300)
        desk.controller.followWindow()
        #expect(Set(desk.controller.dims.keys) == [2])
        // Over the menu bar, nothing is left to mark. Back again, it is.
        desk.live[7]?.frame = BTRect(x: 1000, y: 0, width: 1000, height: 800)
        desk.controller.followWindow()
        #expect(desk.controller.borderPanel == nil && desk.controller.dims.isEmpty)
        desk.live[7]?.frame = open
        desk.controller.followWindow()
        #expect(desk.controller.borderPanel != nil && Set(desk.controller.dims.keys) == [1])
    }

    @Test func aWindowThatIsNotOnScreenChangesNothing() {
        let desk = Desk(FocusEffects(border: .thin, dimming: .light))
        desk.live[7] = .init(frame: open, isOnScreen: false)
        let target = FocusHaloTarget(windowID: WindowID(rawValue: "w7"), frame: open, windowNumber: 7, cornerRadius: 16)
        #expect(!desk.controller.show(target))
        #expect(desk.controller.target == nil && desk.controller.borderPanel == nil && desk.controller.dims.isEmpty)
        desk.live[7]?.isOnScreen = true
        #expect(desk.controller.show(target) && desk.controller.isTargetOnScreen)
    }

    @Test func panelsOfAnotherDesktopAndOfARemovedDisplayAreReplaced() throws {
        let desk = Desk(FocusEffects(border: .thin, dimming: .light))
        desk.show(7, open)
        let border = try #require(desk.controller.borderPanel), dim = try #require(desk.controller.dims[1])
        let other = try #require(desk.controller.dims[2])
        desk.away = [ObjectIdentifier(border), ObjectIdentifier(dim)]
        desk.screens.removeLast()
        desk.show(7, open)
        #expect(desk.controller.borderPanel !== border && desk.controller.dims[1] !== dim && desk.controller.dims.count == 1)
        #expect(border.contentView == nil && dim.contentView == nil && other.contentView == nil)
    }

    @Test func aDragHidesTheBorderAndKeepsTheDimming() throws {
        let desk = Desk(FocusEffects(border: .thin, dimming: .light))
        desk.show(7, open)
        desk.controller.pauseBorder()
        #expect(desk.controller.borderLayer?.opacity == 0 && desk.controller.dims.count == 2)
        #expect(desk.controller.borderLayer?.animation(forKey: "opacity")?.duration == FocusFrameController.pauseTime)
        #expect(desk.controller.border(for: WindowID(rawValue: "w7")) == nil, "A Glide shows no border during a drag")
        desk.live[7]?.frame = BTRect(x: 300, y: 200, width: 400, height: 300)
        desk.controller.resumeBorder()
        #expect(desk.controller.borderLayer?.opacity == 1)
        #expect(desk.controller.borderPanel?.frame.minX == 298)
    }

    @Test func aGlideBorrowsTheBorderAndReturnsItAtTheNewPlace() throws {
        let desk = Desk(FocusEffects(border: .medium))
        desk.show(7, open)
        let id = WindowID(rawValue: "w7")
        #expect(desk.controller.border(for: id) != nil && desk.controller.border(for: WindowID(rawValue: "w8")) == nil)
        desk.controller.glideBegan(with: id, at: 100.05)
        let layer = try #require(desk.controller.borderLayer)
        #expect(layer.opacity == 0)
        // Core Animation shows it until the picture can be seen.
        #expect(layer.animation(forKey: "opacity")?.duration == 100.05 - 100)
        desk.live[7]?.frame = BTRect(x: 0, y: 30, width: 1000, height: 770)
        desk.controller.followWindow()
        #expect(desk.controller.borderPanel?.frame.minX == 96, "The border stays while it is still visible")
        desk.controller.glideEnded()
        #expect(layer.opacity == 1 && layer.animation(forKey: "opacity") == nil)
        #expect(desk.controller.borderPanel?.frame.minX == -4)
    }

    @Test func aNewLookReplacesTheBorderAndOffFreesEverything() throws {
        let desk = Desk(FocusEffects(border: .medium, dimming: .light))
        desk.show(7, open)
        let first = try #require(desk.controller.borderPanel)
        desk.controller.effects.dimming = .strong
        #expect(desk.controller.borderPanel === first)
        #expect(desk.controller.dims[1]?.contentView?.layer?.sublayers?.first?.opacity == Float(0.45))
        for style in FocusBorderStyle.allCases {
            desk.controller.effects.borderStyle = style
            #expect(desk.controller.borderLayer != nil)
        }
        #expect(first.contentView == nil)
        desk.controller.effects.isEnabled = false
        #expect(desk.controller.borderPanel == nil && desk.controller.dims.isEmpty)
    }

    /// The light of a glow must not wash over the document.
    @Test(arguments: FocusBorderStyle.allCases) func theWindowsContentStaysClear(_ style: FocusBorderStyle) throws {
        let look = try #require(FocusBorderLook(FocusEffects(border: .thick, borderStyle: style)))
        let layer = FocusBorderDrawing.make(look, scale: 1)
        FocusBorderDrawing.position(layer, look: look, on: CGRect(x: 60, y: 60, width: 200, height: 120), radius: 16, inset: 0.5)
        let root = CALayer()
        root.frame = CGRect(x: 0, y: 0, width: 320, height: 240)
        root.addSublayer(layer)
        if let folder = ProcessInfo.processInfo.environment["BETTERTILE_FOCUS_BORDER_PICTURES"] {
            root.backgroundColor = .white
            try NSBitmapImageRep(cgImage: render(root)).representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(style).png"))
            root.backgroundColor = nil
        }
        let image = NSBitmapImageRep(cgImage: try render(root))
        func alpha(_ x: Int, _ y: Int) -> CGFloat { image.colorAt(x: x, y: y)?.alphaComponent ?? -1 }
        #expect(alpha(160, 120) < 0.01 && alpha(66, 120) < 0.02 && alpha(160, 66) < 0.02)
        #expect(alpha(58, 120) > 0.6, "The line touches the window")
    }

    private func render(_ layer: CALayer) throws -> CGImage {
        let size = layer.bounds.size
        let context = try #require(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        layer.render(in: context)
        return try #require(context.makeImage())
    }
}
