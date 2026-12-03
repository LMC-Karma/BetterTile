import AppKit
import IOSurface
import BetterTileCore
@testable import BetterTileMacOS
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .settingsUI) struct LayoutWheelSlotListTests {
    private let compass = ["Top", "Top right", "Right", "Bottom right", "Bottom", "Bottom left", "Left", "Top left"]

    @Test func customListsEightCompassSlotsWhoseLabelsNeverBecomeTheCommand() {
        var wheel = LayoutWheelConfiguration()
        let editing = LayoutWheelEditorSelection.slot(.init(ring: .inner, sector: .right))
        var content = LayoutWheelSlotListContent(wheel: wheel, editing: editing)
        #expect(content.title == "Slots" && content.switcher == .none)
        #expect(content.rows.map(\.label) == compass)
        #expect(content.rows.map(\.command) == wheel.innerSlots)
        #expect(content.rows.filter(\.isSelected).map(\.item) == [editing])
        editing.assign(.repairBento, in: &wheel)
        content = LayoutWheelSlotListContent(wheel: wheel, editing: editing)
        #expect(content.rows.map(\.label) == compass)
        #expect(content.rows[2].command == .repairBento)
    }

    @Test func twoLevelsSwitchBetweenRingsAndKeepsTheSector() {
        let wheel = LayoutWheelConfiguration(levelCount: .two)
        let inner = LayoutWheelEditorSelection.slot(.init(ring: .inner, sector: .bottomLeft))
        var content = LayoutWheelSlotListContent(wheel: wheel, editing: inner)
        #expect(content.title == "Inner ring" && content.switcher == .innerOuter(selectedInner: true))
        let outer = LayoutWheelSlotListContent.switching(inner, toFirst: false, in: wheel)
        #expect(outer == .slot(.init(ring: .outer, sector: .bottomLeft)))
        content = LayoutWheelSlotListContent(wheel: wheel, editing: outer)
        #expect(content.title == "Outer ring" && content.switcher == .innerOuter(selectedInner: false))
        #expect(content.rows.map(\.command) == wheel.outerSlots)
        #expect(content.rows.map(\.label) == compass)
        #expect(LayoutWheelSlotListContent.switching(outer, toFirst: true, in: wheel) == inner)
    }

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

    @Test func addChildAppendsWithoutTouchingQuickFlickAndRemoveAndReorderKeepSelectionValid() {
        var wheel = LayoutWheelConfiguration(style: .grouped)
        var editing = LayoutWheelEditorSelection.group(.top)
        let quick = wheel.group(at: .top).quickAction
        editing.addChild(in: &wheel)
        #expect(editing == .child(.top, 3))
        #expect(wheel.group(at: .top).quickAction == quick)
        #expect(wheel.group(at: .top).options == [.windowAction(.almostMaximize), .windowAction(.center),
                                                  .windowAction(.centerResize), nil])
        editing.assign(.repairBento, in: &wheel)
        editing.moveChild(by: -1, in: &wheel)
        #expect(editing == .child(.top, 2))
        #expect(wheel.group(at: .top).options[2] == .repairBento)
        editing.moveChild(by: 1, in: &wheel)
        editing.moveChild(by: 1, in: &wheel) // past the end: no change
        #expect(editing == .child(.top, 3))
        editing.removeChild(in: &wheel)
        #expect(editing == .child(.top, 2))
        #expect(wheel.group(at: .top) == .defaults(at: .top))
        let rows = LayoutWheelSlotListContent(wheel: wheel, editing: editing).rows
        #expect(rows.count == 4 && rows[3].isSelected)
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

    @Test func centreLabelsUseCompassNamesAndGroupTitles() {
        let one = LayoutWheelConfiguration()
        #expect(LayoutWheelEditorSelection.slot(.init(ring: .inner, sector: .top)).centreLabel(in: one) == ("Top", "Top Half"))
        let two = LayoutWheelConfiguration(levelCount: .two)
        #expect(LayoutWheelEditorSelection.slot(.init(ring: .outer, sector: .top)).centreLabel(in: two).title == "Outer · Top")
        let grouped = LayoutWheelConfiguration(style: .grouped)
        #expect(LayoutWheelEditorSelection.group(.top).centreLabel(in: grouped) == ("Size", "Maximize"))
        #expect(LayoutWheelEditorSelection.group(.topRight).centreLabel(in: grouped) == ("Thirds", "Open fan"))
        #expect(LayoutWheelEditorSelection.child(.top, 0).centreLabel(in: grouped) == ("Size", "Almost Maximize"))
    }

    @Test func editorOverlaysSitOnTheRenderedRingsAndFansStayClearOfChevrons() {
        for levels in LayoutWheelLevelCount.allCases {
            for style in LayoutWheelStyle.allCases {
                let geometry = LayoutWheelEditorGeometry(wheel: .init(style: style, levelCount: levels), allFans: false, expanded: [])
                #expect(geometry.radius == (levels == .two ? 188 : 162))
                // The drawn rim is today's editor size, and each band ends where the body's rings do.
                #expect(abs(geometry.body.outerRadius * geometry.bodyScale - geometry.radius) < 0.001)
                #expect(geometry.bands.count == levels.rawValueCount)
                #expect(geometry.bands.first?.inner == geometry.hubRadius && geometry.bands.last?.outer == geometry.radius)
            }
            var wheel = LayoutWheelConfiguration(style: .grouped, levelCount: levels)
            var left = wheel.group(at: .left)
            left.options = Array(repeating: .windowAction(.center), count: 6)
            wheel.setGroup(left, at: .left)
            let all = LayoutWheelEditorGeometry(wheel: wheel, allFans: true, expanded: Set(LayoutWheelSector.allCases))
            var children: [CGPoint] = []
            for sector in all.visibleFans {
                for index in wheel.group(at: sector).options.indices {
                    let point = all.childPoint(sector, index: index)
                    // A child's edge stays outside every chevron's 28 pt hit area.
                    #expect(hypot(point.x, point.y) - LayoutWheelEditorGeometry.childSize / 2 > all.chevronRadius + 14)
                    children.append(point)
                }
            }
            for (index, a) in children.enumerated() {
                for b in children[(index + 1)...] {
                    #expect(hypot(a.x - b.x, a.y - b.y) >= LayoutWheelEditorGeometry.childSize)
                }
            }
            #expect(all.contentBounds.contains(CGRect(x: -320, y: -320, width: 640, height: 640)))
        }
    }

    @Test func oneFanFitsItsContentAtEverySectorAndLevel() {
        for levels in LayoutWheelLevelCount.allCases {
            let wheel = LayoutWheelConfiguration(style: .grouped, levelCount: levels)
            for sector in LayoutWheelSector.allCases {
                let one = LayoutWheelEditorGeometry(wheel: wheel, allFans: false, expanded: [sector])
                let all = LayoutWheelEditorGeometry(wheel: wheel, allFans: true, expanded: Set(LayoutWheelSector.allCases))
                #expect(one.contentBounds.height < all.contentBounds.height)
                #expect(all.contentBounds.contains(one.contentBounds))
            }
        }
    }

    @Test func pageRendersEveryEditorStateWithTheRealBody() throws {
        let directory = ProcessInfo.processInfo.environment["BT_WHEEL_SETTINGS_SNAPSHOTS"]
        let states: [(String, LayoutWheelStyle, LayoutWheelLevelCount, Bool)] = [
            ("custom-one", .custom, .one, false), ("custom-two", .custom, .two, false),
            ("grouped-two", .grouped, .two, false), ("allfans", .grouped, .one, true),
        ]
        for dark in [false, true] {
            for (name, style, levels, allFans) in states {
              // 712 pt is the page at the 980 pt minimum window.
              for width in name == "grouped-two" ? [830.0, 712.0] : [830.0] {
                let system = FakeAppWindowSystem()
                let model = makeModel(system: system)
                defer { model.shutdown() }
                model.updateConfiguration {
                    $0.layoutWheel.style = style
                    $0.layoutWheel.levelCount = levels
                    $0.layoutWheel.appearance.liquid.appearance = dark ? .dark : .light
                }
                let before = model.configuration
                let host = try SettingsSnapshotHost(LayoutWheelSettings(model: model, initiallyShowsAllFans: allFans),
                    dark: dark, width: width, height: 2700, fitHeight: false)
                defer { host.close() }
                for _ in 0..<3 { host.settle() }
                let bitmap = try host.render()
                #expect(model.configuration == before)
                #expect(system.frameWriteCounts.isEmpty)
                if let directory {
                    let folder = URL(filePath: directory)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let data = try #require(bitmap.representation(using: .png, properties: [:]))
                    try data.write(to: folder.appending(path: "editor-\(name)-\(Int(width))-\(dark ? "dark" : "light").png"))
                }
              }
            }
        }
    }

    /// This page's own cache, watched through a weak reference. (A process-wide count of caches raced with
    /// other tests running at the same time.)
    @Test func closingTheWindowFreesTheBodyCacheAndThePage() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        weak var hosting: NSView?
        weak var window: NSWindow?
        weak var cache: LayoutWheelEditorBody?
        try autoreleasepool {
            let bodies = LayoutWheelEditorBody()
            cache = bodies
            let host = try SettingsSnapshotHost(LayoutWheelSettings(model: model, initiallyShowsAllFans: true, bodies: bodies),
                dark: false, width: 830, height: 760, fitHeight: false)
            hosting = host.view
            window = host.window
            for _ in 0..<3 { host.settle() }
            model.updateConfiguration { $0.layoutWheel.style = .grouped }
            for _ in 0..<3 { host.settle() }
            #expect(bodies.renderCount > 0, "The page used its cache")
            host.close()
        }
        // Tasks the page started (style pictures) finish on the main actor once this test yields to it.
        for _ in 0..<20 {
            await Task.yield()
            turnNativeRunLoop(1)
        }
        #expect(hosting == nil)
        #expect(window == nil)
        #expect(cache == nil, "Closing the window frees the page's body cache")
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

    /// The preview leaving its window, or moving to another, removes the monitor; with no window none is installed.
    @Test func escapeMonitorGoesWhenThePreviewLeavesItsWindow() {
        let first = NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless,
                             backing: .buffered, defer: false)
        let second = NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless,
                              backing: .buffered, defer: false)
        first.isReleasedWhenClosed = false
        second.isReleasedWhenClosed = false
        defer { first.close(); second.close() }
        let escape = LayoutWheelPreviewEscape()
        escape.arm { true }
        #expect(!escape.isArmed, "No window, no monitor")
        escape.window = first
        escape.arm { true }
        #expect(escape.isArmed)
        escape.window = second
        #expect(!escape.isArmed, "Moving to another window removes the monitor")
        escape.arm { true }
        #expect(escape.isArmed)
        escape.window = nil
        #expect(!escape.isArmed, "Leaving the window removes the monitor")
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

    @Test func blurMaskFollowsTheViewSizeAndTheFans() {
        let view = LayoutWheelEditorBlurView(frame: .init(x: 0, y: 0, width: 200, height: 100))
        let wheel = LayoutWheelEditorBlur.Circle(center: .init(x: 50, y: 25), radius: 10)
        view.setCircles([wheel], canvasSize: .init(width: 200, height: 100))
        view.layout()
        #expect(view.maskPath.boundingBox == CGRect(x: 40, y: 65, width: 20, height: 20))
        // The canvas grows (a fan opened) before new circles arrive: the old ones scale with it.
        view.frame = .init(x: 0, y: 0, width: 400, height: 200)
        view.layout()
        #expect(view.maskPath.boundingBox == CGRect(x: 80, y: 130, width: 40, height: 40))
        // A fan droplet joins and later leaves; no circle stays behind.
        let child = LayoutWheelEditorBlur.Circle(center: .init(x: 350, y: 20), radius: 24)
        view.setCircles([wheel, child], canvasSize: .init(width: 400, height: 200))
        view.layout()
        #expect(view.maskPath.boundingBox == CGRect(x: 40, y: 156, width: 334, height: 48))
        view.setCircles([wheel], canvasSize: .init(width: 400, height: 200))
        view.layout()
        #expect(view.maskPath.boundingBox == CGRect(x: 40, y: 165, width: 20, height: 20))
        #expect((view.layer?.mask as? CAShapeLayer)?.path == view.maskPath)
    }
}

private extension LayoutWheelLevelCount {
    var rawValueCount: Int { self == .two ? 2 : 1 }
}
