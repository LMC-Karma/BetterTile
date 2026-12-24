import AppKit
import IOSurface
import BetterTileCore
@testable import BetterTileMacOS
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .settingsUI) struct LayoutWheelSlotListTests {

    @Test func groupedListsQuickFlickThenChildrenAndSwitchesToTheInnerRing() {
        let wheel = LayoutWheelConfiguration(style: .grouped, levelCount: .two)
        var content = LayoutWheelSlotListContent(wheel: wheel, editing: .group(.top))
        #expect(content.ring == .group(.top) && content.title == "Quick flick")
        #expect(content.switcher == .groupsInner(selectedGroups: true))
        #expect(content.rows.map(\.label) == ["Quick flick", "Almost Maximize", "Center", "Center Resize"])
        #expect(content.rows.first?.command == .windowAction(.maximize))
        #expect(content.rows.first?.isSelected == true)
        content = LayoutWheelSlotListContent(wheel: wheel, editing: .child(.top, 1))
        #expect(content.title == "Center" && content.rows.filter(\.isSelected).map(\.item) == [.child(.top, 1)])
        let inner = LayoutWheelSlotListContent.switching(.child(.top, 1), toFirst: false, in: wheel)
        #expect(inner == .slot(.init(ring: .inner, sector: .top)))
        content = LayoutWheelSlotListContent(wheel: wheel, editing: inner)
        #expect(content.title == "Inner ring" && content.switcher == .groupsInner(selectedGroups: false))
        #expect(content.rows.map(\.command) == wheel.groupedInnerSlots)
        #expect(LayoutWheelSlotListContent.switching(inner, toFirst: true, in: wheel) == .group(.top))
        // One Level has no inner ring to switch to.
        #expect(LayoutWheelSlotListContent(wheel: .init(style: .grouped), editing: .group(.top)).switcher == .none)
    }

    @Test func resetsRestoreCoreDefaults() {
        for style in LayoutWheelStyle.allCases {
            for levels in LayoutWheelLevelCount.allCases {
                var wheel = LayoutWheelConfiguration(style: style, levelCount: levels)
                let defaults = wheel
                let ring: LayoutWheelRing = style == .custom && levels == .two ? .outer : .inner
                guard style == .custom || levels == .two else { continue }
                for sector in LayoutWheelSector.allCases {
                    let slot = LayoutWheelEditorSelection.slot(.init(ring: ring, sector: sector))
                    #expect(slot.defaultCommand(in: wheel) == defaults.command(at: .init(ring: ring, sector: sector)))
                    slot.assign(.windowAction(.restore), in: &wheel)
                    slot.assign(slot.defaultCommand(in: wheel), in: &wheel)
                }
                #expect(wheel == defaults)
            }
        }
        #expect(LayoutWheelEditorSelection.group(.top).defaultCommand(in: .init(style: .grouped)) == nil)
    }

    @Test func escapeCancelsOnlyInItsWindowWhileArmedAndPassesOtherKeys() {
        var cancels = 0
        var cancellable = true
        weak var released: LayoutWheelPreviewEscape?
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let here = window.windowNumber
        do {
            let escape = LayoutWheelPreviewEscape()
            released = escape
            escape.window = window
            #expect(!escape.consumes(keyCode: 53, windowNumber: here)) // unarmed: Escape goes on (closes a sheet)
            escape.arm { cancels += 1; return cancellable }
            #expect(escape.isArmed)
            #expect(escape.consumes(keyCode: 53, windowNumber: here) && cancels == 1)
            #expect(!escape.consumes(keyCode: 53, windowNumber: here + 1) && cancels == 1) // another window
            #expect(!escape.consumes(keyCode: 36, windowNumber: here) && cancels == 1) // Return passes on
            cancellable = false
            #expect(!escape.consumes(keyCode: 53, windowNumber: here)) // nothing left to cancel: Escape goes on
            escape.disarm()
            #expect(!escape.isArmed && !escape.consumes(keyCode: 53, windowNumber: here))
            escape.arm { true }
        }
        #expect(released == nil) // an armed helper removes its monitor and is freed
        window.close()
    }

    /// Settings keeps its window after closing it, so closing must remove the monitor itself.
    @Test func escapeMonitorGoesWhenItsWindowClosesEvenIfTheWindowLives() {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let escape = LayoutWheelPreviewEscape()
        escape.window = window
        escape.arm { true }
        #expect(escape.isArmed)
        window.close()
        #expect(!escape.isArmed, "Closing the window removes the monitor")
        #expect(!escape.consumes(keyCode: 53, windowNumber: window.windowNumber))
    }

    @Test func reopeningTheWindowRendersTheBodyAgain() throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        var renders = 0
        let bodies = LayoutWheelEditorBody { _ in
            renders += 1
            return IOSurface(properties: [.width: 4, .height: 4, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA])
                .map { .init(body: $0, diameter: 4, droplet: nil) }
        }
        let host = try SettingsSnapshotHost(LayoutWheelSettings(model: model, bodies: bodies),
                                            dark: false, width: 830, height: 760, fitHeight: false)
        defer { host.close() }
        for _ in 0..<3 { host.settle() }
        #expect(bodies.hasPicture && renders == 1)
        #expect(surfaceViews(in: host.view).contains { $0.showsSurface })
        // Settings keeps its window after a close; the layers must still let go of the still.
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: host.window)
        #expect(!bodies.hasPicture && !bodies.isActive)
        #expect(!surfaceViews(in: host.view).contains { $0.showsSurface })
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: host.window)
        for _ in 0..<3 { host.settle() }
        #expect(bodies.hasPicture && renders == 2)
        #expect(surfaceViews(in: host.view).contains { $0.showsSurface })
    }

    @Test func aSurfaceLayerLetsGoWhenItsWindowClosesEvenWithoutAnUpdate() throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 40, height: 40), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        weak var released: IOSurface?
        let view = LayoutWheelSurfaceView.SurfaceLayerView(frame: .init(x: 0, y: 0, width: 20, height: 20))
        try autoreleasepool {
            let surface = try #require(IOSurface(properties: [.width: 8, .height: 8, .bytesPerElement: 4,
                                                              .pixelFormat: kCVPixelFormatType_32BGRA]))
            released = surface
            window.contentView?.addSubview(view)
            view.show(surface, circular: true)
        }
        #expect(view.showsSurface && released != nil)
        window.close() // the window stays alive, as Settings' does
        #expect(!view.showsSurface)
        #expect(released == nil)
        // Taken out of a window or dismantled, it also lets go.
        let other = try #require(IOSurface(properties: [.width: 8, .height: 8, .bytesPerElement: 4,
                                                        .pixelFormat: kCVPixelFormatType_32BGRA]))
        view.show(other, circular: false)
        view.removeFromSuperview()
        #expect(!view.showsSurface)
    }

    private func surfaceViews(in view: NSView) -> [LayoutWheelSurfaceView.SurfaceLayerView] {
        ((view as? LayoutWheelSurfaceView.SurfaceLayerView).map { [$0] } ?? []) + view.subviews.flatMap(surfaceViews)
    }

}

private extension LayoutWheelLevelCount {
    var rawValueCount: Int { self == .two ? 2 : 1 }
}
