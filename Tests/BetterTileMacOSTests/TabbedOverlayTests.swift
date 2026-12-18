import AppKit
import BetterTileCore
import Testing
@testable import BetterTileMacOS

@Test(.macOSTestApplication) @MainActor func curtainExcludesOnlyOccupiedStripsAndUpdatesDuringResize() throws {
    _ = NSApplication.shared
    let id = WindowID(rawValue: "cutout-window")
    var state = TabbedLayoutState(preset: .columns)
    state.reconcile(windowIDs: [id], removed: [], focused: id)
    let bounds = BTRect(x: 12000, y: 100, width: 1000, height: 800)
    var curtain: TabbedCurtainView?
    let overlay = TabbedOverlayController(orderPanel: { panel, mode, _ in
        if mode == .below { curtain = panel.contentView as? TabbedCurtainView }
    })
    defer { overlay.hide() }
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: [id: 7], curtainAnchorWindowNumber: 7)
    let view = try #require(curtain)
    #expect(view.excludedStrips.count == 1)
    let before = try #require(view.excludedStrips.first)
    #expect(before.minY == 0 && before.height == TabbedLayoutState.headerHeight)
    let divider = try #require(state.dividers(in: bounds).first?.branchID)
    let adjusted = state.adjustDivider(divider, by: 0.1, in: bounds)
    #expect(adjusted)
    overlay.refreshResize(state: state, bounds: bounds)
    #expect(view.excludedStrips.first?.width != before.width)
    let mask = try #require(view.layer?.mask as? CAShapeLayer)
    let path = try #require(mask.path)
    let strip = try #require(view.excludedStrips.first)
    #expect(!path.contains(CGPoint(x: strip.midX, y: 17), using: .evenOdd))
    #expect(path.contains(CGPoint(x: strip.minX + 1, y: strip.minY + 1), using: .evenOdd)) // Rounded corners stay covered.
    #expect(path.contains(CGPoint(x: strip.midX, y: 100), using: .evenOdd))
    #expect(path.contains(CGPoint(x: 900, y: 17), using: .evenOdd)) // Empty pane remains covered.
    #expect(view.hitTest(NSPoint(x: strip.midX, y: 17)) === view)
}

@Test(.macOSTestApplication, arguments: [false, true], ["release", "failure", "escape", "hide", "remove", "placement"])
@MainActor func tabReorderingMovesBeforeReleaseAndRestoresOnInterruption(reduceMotion: Bool, ending: String) throws {
    _ = NSApplication.shared
    let ids = (0..<3).map { WindowID(rawValue: "reactive-\($0)") }
    var state = TabbedLayoutState()
    state.reconcile(windowIDs: ids, removed: [], focused: ids[0])
    let bounds = BTRect(x: 12000, y: 0, width: 800, height: 600)
    let ticks = ResizeDisplayLink(automatic: false)
    let overlay = TabbedOverlayController(dragTicks: ticks)
    defer { overlay.hide() }
    overlay.refresh(state: state, bounds: bounds, windows: [])
    let view = try #require(NSApp.windows.compactMap(\.contentView).compactMap { $0 as? TabbedPaneView }.first { $0.pane.id == state.panes[0].id })
    view.layoutSubtreeIfNeeded()
    view.content.reduceMotion = { reduceMotion }
    let panel = try #require(view.window)
    func event(_ type: NSEvent.EventType, x: Double) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 17), modifierFlags: [], timestamp: 0,
                                        windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    var moves: [Int?] = []
    overlay.onIntent = { if case let .move(_, _, index, _) = $0 { moves.append(index) } }
    overlay.acceptsTabDrags = false
    view.mouseDown(with: try event(.leftMouseDown, x: 80))
    view.mouseDragged(with: try event(.leftMouseDragged, x: 650))
    ticks.fire()
    #expect(!overlay.isInteracting)
    #expect(view.content.previewOrder == nil)
    view.mouseUp(with: try event(.leftMouseUp, x: 650))
    overlay.acceptsTabDrags = true
    view.mouseDown(with: try event(.leftMouseDown, x: 80))
    view.mouseDragged(with: try event(.leftMouseDragged, x: 650))
    ticks.fire()
    #expect(view.content.previewOrder == [ids[1], ids[2], ids[0]])
    #expect(view.pane.tabs == ids)
    #expect(moves.isEmpty)
    let layers = view.content.subviews.flatMap(\.subviews).compactMap(\.layer)
    #expect(layers.contains { $0.animation(forKey: "tabPosition") != nil } == !reduceMotion)
    overlay.refresh(state: state, bounds: bounds, windows: [])
    #expect(layers.contains { $0.animation(forKey: "tabPosition") != nil } == !reduceMotion)
    // Returning across the same boundaries must restore the original order.
    view.mouseDragged(with: try event(.leftMouseDragged, x: 80))
    ticks.fire()
    #expect(view.content.previewOrder == ids)
    view.mouseDragged(with: try event(.leftMouseDragged, x: 650))
    ticks.fire()
    switch ending {
    case "escape": overlay.cancelInteraction()
    case "hide": overlay.hide()
    case "placement": overlay.acceptsTabDrags = false
    case "remove":
        state.reconcile(windowIDs: Array(ids.dropFirst()), removed: [ids[0]], focused: ids[1])
        overlay.refresh(state: state, bounds: bounds, windows: [])
    default: break
    }
    view.mouseUp(with: try event(.leftMouseUp, x: 650))
    #expect(moves == (["release", "failure"].contains(ending) ? [2] : []))
    if ending == "failure" {
        #expect(overlay.isDropPending)
        overlay.completeDrop()
        #expect(view.pane.tabs == ids)
    }
    if ending == "release" {
        #expect(view.content.previewOrder == [ids[1], ids[2], ids[0]])
        #expect(overlay.isDropPending)
        overlay.refresh(state: state, bounds: bounds, windows: [])
        #expect(view.content.previewOrder == [ids[1], ids[2], ids[0]])
        // A successful commit arrives later, without displaying the old order.
        state.move(ids[0], to: state.panes[0].id, at: 2)
        overlay.refresh(state: state, bounds: bounds, windows: [])
        #expect(view.pane.tabs == [ids[1], ids[2], ids[0]])
        overlay.completeDrop()
    }
    #expect(view.content.previewOrder == nil)
    #expect(!overlay.isInteracting)
    #expect(view.content.subviews.flatMap(\.subviews).allSatisfy { $0.layer?.animation(forKey: "tabPosition") == nil })
}

@Test(.macOSTestApplication) @MainActor func tabbedCurtainCoversContentBelowItsSelectedWindow() throws {
    _ = NSApplication.shared
    let id = WindowID(rawValue: "curtain-selected")
    var state = TabbedLayoutState(preset: .columns)
    state.reconcile(windowIDs: [id], removed: [], focused: id)
    var ordered: [(NSPanel, NSWindow.OrderingMode, Int)] = []
    let overlay = TabbedOverlayController(orderPanel: { ordered.append(($0, $1, $2)) })
    defer { overlay.hide() }
    overlay.refresh(state: state, bounds: BTRect(x: 12000, y: 100, width: 1000, height: 800),
                    windows: [], selectedWindowNumbers: [id: 123], curtainAnchorWindowNumber: 123)

    let curtains = ordered.filter { $0.1 == .below }
    #expect(curtains.count == 1) // The other pane is empty.
    let (panel, _, number) = try #require(curtains.first)
    #expect(number == 123)
    #expect(panel.level == .normal)
    #expect(!panel.ignoresMouseEvents) // Clicks must not reach a hidden tab.
    #expect(!panel.canBecomeKey && !panel.canBecomeMain)
    #expect(!panel.isAccessibilityElement())
    #expect(panel.collectionBehavior.contains([.transient, .ignoresCycle]))
    #expect(!panel.collectionBehavior.contains(.canJoinAllSpaces))
    #expect(overlay.windowNumbers.contains(panel.windowNumber))
    let frame = CoordinateConverter.toTopLeft(panel.frame, mainScreenFrame: NSScreen.screens.first!.frame)
    #expect(frame == BTRect(x: 12000, y: 100, width: 1000, height: 800))
}

@Test(.macOSTestApplication) @MainActor func tabbedChromeJoinsTheNormalStackAboveSelectedWindows() throws {
    _ = NSApplication.shared
    let id = WindowID(rawValue: "anchored-selected")
    var state = TabbedLayoutState(preset: .columns)
    state.reconcile(windowIDs: [id], removed: [], focused: id)
    var ordered: [(NSPanel, NSWindow.OrderingMode, Int)] = []
    let overlay = TabbedOverlayController(orderPanel: { ordered.append(($0, $1, $2)) })
    defer { overlay.hide() }
    let bounds = BTRect(x: 12000, y: 100, width: 1000, height: 800)
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: [id: 123], curtainAnchorWindowNumber: 123)

    // The strip and the empty pane sit directly above the selected window,
    // so any window in front of it, such as Settings, also covers them.
    let chrome = ordered.filter { $0.1 == .above }
    #expect(chrome.count == 2)
    #expect(chrome.allSatisfy { $0.0.level == .normal && $0.2 == 123 })
    #expect(Set(chrome.map(\.0.windowNumber)).isSubset(of: overlay.windowNumbers))

    // Without an exact identity, chrome floats as before.
    ordered.removeAll()
    overlay.refresh(state: state, bounds: bounds, windows: [])
    #expect(ordered.isEmpty)
    let strips = NSApp.windows.compactMap { $0 as? NSPanel }.filter { panel in
        chrome.contains { $0.0 === panel }
    }
    #expect(strips.count == 2)
    #expect(strips.allSatisfy { $0.level == .floating && $0.isVisible })
}

@Test(.macOSTestApplication) @MainActor func clickingATabbedCurtainSelectsItsPanesSelectedWindow() throws {
    _ = NSApplication.shared
    let first = WindowID(rawValue: "click-first"), second = WindowID(rawValue: "click-second")
    var state = TabbedLayoutState()
    state.reconcile(windowIDs: [first, second], removed: [], focused: first)
    var curtain: NSPanel?
    let overlay = TabbedOverlayController(orderPanel: { panel, mode, _ in if mode == .below { curtain = panel } })
    defer { overlay.hide() }
    overlay.refresh(state: state, bounds: BTRect(x: 12000, y: 0, width: 1000, height: 800),
                    windows: [], selectedWindowNumbers: [first: 7, second: 8], curtainAnchorWindowNumber: 7)
    let panel = try #require(curtain)
    let view = try #require(panel.contentView as? TabbedCurtainView)
    #expect(view.acceptsFirstMouse(for: nil))
    #expect(view.hitTest(NSPoint(x: 10, y: 10)) === view)
    var selected: [WindowID] = []
    overlay.onIntent = { if case let .select(id) = $0 { selected.append(id) } }
    let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 10, y: 10), modifierFlags: [],
                                                timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                                eventNumber: 0, clickCount: 1, pressure: 1))
    view.mouseDown(with: event)
    #expect(selected == [first])
}

@Test(.macOSTestApplication) @MainActor func tabbedCurtainFollowsResizeAndSelectionAndHidesWithoutAnExactWindow() throws {
    _ = NSApplication.shared
    let bounds = BTRect(x: 12000, y: 0, width: 1000, height: 800)
    let first = WindowID(rawValue: "curtain-first"), second = WindowID(rawValue: "curtain-second")
    var state = TabbedLayoutState(preset: .columns)
    state.reconcile(windowIDs: [first, second], removed: [], focused: first)
    // Real AppKit ordering against our own off-screen windows. Cross-app
    // ordering still needs the maintainer's live experiment.
    let targets = (0..<2).map { _ in
        NSPanel(contentRect: CoordinateConverter.toAppKit(bounds, mainScreenFrame: NSScreen.screens.first!.frame),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    }
    defer { targets.forEach { $0.orderOutForTesting() } }
    targets.forEach { $0.orderFrontForTesting() }
    let numbers = [first: targets[0].windowNumber, second: targets[1].windowNumber]
    var ordered: [(NSPanel, Int)] = []
    let overlay = TabbedOverlayController(orderPanel: { panel, mode, number in
        if mode == .below { ordered.append((panel, number)) }
        panel.order(mode, relativeTo: number)
    })
    defer { overlay.hide() }
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: numbers, curtainAnchorWindowNumber: state.selectedWindowIDs.first.flatMap { numbers[$0] })
    let curtain = try #require(ordered.first?.0)
    #expect(curtain.isVisible)
    let divider = try #require(state.dividers(in: bounds).first?.branchID)
    let adjusted = state.adjustDivider(divider, by: 0.1, in: bounds)
    #expect(adjusted)
    overlay.refreshResize(state: state, bounds: bounds)
    let frame = CoordinateConverter.toTopLeft(curtain.frame, mainScreenFrame: NSScreen.screens.first!.frame)
    #expect(frame == bounds)
    #expect(ordered.count == 1) // Resizing does not raise or reorder tabs.

    state.select(second)
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: numbers, curtainAnchorWindowNumber: state.selectedWindowIDs.first.flatMap { numbers[$0] })
    #expect(ordered.last?.0 === curtain)
    #expect(ordered.last?.1 == targets[1].windowNumber)
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: [second: 0])
    #expect(!curtain.isVisible)
    #expect(ordered.count == 2)
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: numbers, curtainAnchorWindowNumber: state.selectedWindowIDs.first.flatMap { numbers[$0] })
    let replacement = try #require(ordered.last?.0)
    state.reconcile(windowIDs: [], removed: [first, second], focused: nil)
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: numbers, curtainAnchorWindowNumber: state.selectedWindowIDs.first.flatMap { numbers[$0] })
    #expect(!replacement.isVisible)

    state.reconcile(windowIDs: [first], removed: [], focused: first)
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: numbers, curtainAnchorWindowNumber: state.selectedWindowIDs.first.flatMap { numbers[$0] })
    let final = try #require(ordered.last?.0)
    overlay.hide()
    overlay.refreshResize(state: state, bounds: bounds)
    #expect(!final.isVisible)
}

@Test(.macOSTestApplication, arguments: [false, true], [(false, false), (true, false), (false, true)]) @MainActor
func tabbedCurtainUsesNativeGlassAndSolidAccessibilityFallback(enabled: Bool, options: (Bool, Bool)) {
    _ = NSApplication.shared
    let view = TabbedCurtainView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    view.displayOptions = { (options.0, options.1) }
    view.overlayAppearance = .init(useLiquidGlass: enabled)
    #expect(!view.isAccessibilityElement())
    let showsGlass = enabled && !options.0 && !options.1
    #expect(view.surface.showsGlass == showsGlass)
    #expect(view.surface.glass.style == .regular)
    #expect(view.surface.plateOpacity == (showsGlass ? 0.25 : 1))
    #expect(view.hitTest(NSPoint(x: 200, y: 100)) === view)
    #expect(view.surface.hitTest(NSPoint(x: 200, y: 100)) == nil)
}

@Test(.macOSTestApplication) @MainActor func visibleTabbedCurtainFollowsTheSharedGlassSliderWithoutReordering() throws {
    _ = NSApplication.shared
    let id = WindowID(rawValue: "curtain-slider-window")
    var state = TabbedLayoutState(preset: .columns)
    state.reconcile(windowIDs: [id], removed: [], focused: id)
    var curtain: TabbedCurtainView?
    var orderingCount = 0
    let overlay = TabbedOverlayController(orderPanel: { panel, mode, _ in
        orderingCount += 1
        if mode == .below { curtain = panel.contentView as? TabbedCurtainView }
    })
    defer { overlay.hide() }
    overlay.overlayAppearance = .init(strength: 0)
    overlay.refresh(state: state, bounds: BTRect(x: 12000, y: 100, width: 1000, height: 800),
                    windows: [], selectedWindowNumbers: [id: 7], curtainAnchorWindowNumber: 7)
    let view = try #require(curtain)
    view.displayOptions = { (false, false) }
    view.refreshAppearance()
    #expect(view.surface.plateOpacity == 0.14) // The first presentation uses the saved preference.
    let count = orderingCount
    var previous = 0.0
    for strength in [0.0, 0.5, 1.0] {
        overlay.overlayAppearance.strength = strength
        #expect(view.surface.showsGlass)
        #expect(view.surface.plateOpacity > previous)
        #expect(view.surface.plateOpacity > overlay.overlayAppearance.glassBackingOpacity)
        #expect(view.surface.plateOpacity <= 0.36)
        previous = view.surface.plateOpacity
    }
    #expect(orderingCount == count)
    overlay.overlayAppearance.useLiquidGlass = false
    #expect(!view.surface.showsGlass)
    #expect(view.surface.plateOpacity == 1)
    overlay.overlayAppearance.useLiquidGlass = true
    #expect(view.surface.showsGlass)
}

@Test(.macOSTestApplication) @MainActor func tabbedCurtainFrostFollowsLightAndDarkAppearance() throws {
    _ = NSApplication.shared
    let view = TabbedCurtainView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    view.displayOptions = { (false, false) }
    var colors: [CGColor] = []
    for (name, appearanceName) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        view.appearance = NSAppearance(named: appearanceName)
        view.refreshAppearance()
        let plate = try #require(view.surface.subviews.last)
        colors.append(try #require(plate.layer?.backgroundColor))
        #expect(view.surface.plateOpacity < 1)
        if let directory = ProcessInfo.processInfo.environment["BETTERTILE_TAB_PREVIEW_DIR"] {
            // This bitmap checks the semantic plate only, not native optics.
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("curtain-\(name).png"))
        }
    }
    #expect(colors[0] != colors[1])
}

@Test(.macOSTestApplication) @MainActor func selectingVisibleTabKeepsCrowdedStripPositions() throws {
    _ = NSApplication.shared
    let overlay = TabbedOverlayController()
    defer { overlay.hide() }
    let bounds = BTRect(x: 12000, y: 0, width: 330, height: 500)
    let ids = (0..<9).map { WindowID(rawValue: "stable-tab-\($0)") }
    var state = TabbedLayoutState()
    state.reconcile(windowIDs: ids, removed: [], focused: ids[8])
    overlay.refresh(state: state, bounds: bounds, windows: [])
    let view = try #require(NSApp.windows.compactMap(\.contentView).compactMap { $0 as? TabbedPaneView }
        .first { $0.pane.id == state.panes[0].id })
    let before = view.strip.tabFrame(7)
    state.select(ids[7])
    overlay.refresh(state: state, bounds: bounds, windows: [])
    #expect(view.strip.tabFrame(7) == before)
    #expect(view.strip.visibleRange == 7..<9)
    state.select(ids[0])
    overlay.refresh(state: state, bounds: bounds, windows: [])
    #expect(view.strip.visibleRange.contains(0))
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func tabbedDragUsesReleaseDestination(cancel: Bool) throws {
    _ = NSApplication.shared
    let bounds = BTRect(x: 12000, y: 0, width: 1000, height: 800)
    var state = TabbedLayoutState(preset: .columns)
    let id = WindowID(rawValue: "drag-release")
    state.reconcile(windowIDs: [id], removed: [], focused: id)
    let ticks = ResizeDisplayLink(automatic: false)
    let overlay = TabbedOverlayController(dragTicks: ticks)
    defer { overlay.hide() }
    overlay.refresh(state: state, bounds: bounds, windows: [])
    let view = try #require(NSApp.windows.compactMap(\.contentView).compactMap { $0 as? TabbedPaneView }.first { $0.pane.id == state.panes[0].id })
    let panel = try #require(view.window)
    #expect(view.acceptsFirstMouse(for: nil))
    func event(_ type: NSEvent.EventType, point: BTPoint) throws -> NSEvent {
        let screen = NSPoint(x: point.x, y: NSScreen.screens.first!.frame.maxY - point.y)
        return try #require(NSEvent.mouseEvent(with: type, location: panel.convertPoint(fromScreen: screen), modifierFlags: [],
                                             timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    var destination: UUID?
    overlay.onIntent = { if case let .move(_, pane, _, _) = $0 { destination = pane } }
    view.mouseDown(with: try event(.leftMouseDown, point: BTPoint(x: 12060, y: 17)))
    view.mouseDragged(with: try event(.leftMouseDragged, point: BTPoint(x: 12250, y: 400)))
    ticks.fire()
    #expect(NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(\.subviews)
        .compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Move to Pane 1" })
    view.mouseDragged(with: try event(.leftMouseDragged, point: BTPoint(x: 12750, y: 17)))
    ticks.fire()
    // A refresh while the empty pane holds a provisional tab must remain safe.
    overlay.refresh(state: state, bounds: bounds, windows: [])
    let destinationView = try #require(NSApp.windows.compactMap(\.contentView).compactMap { $0 as? TabbedPaneView }
        .first { $0.pane.id == state.panes[1].id })
    #expect(destinationView.content.previewOrder == [id])
    destinationView.updateAccessibility()
    destinationView.updateToolTips()
    if cancel { overlay.cancelInteraction() }
    view.mouseUp(with: try event(.leftMouseUp, point: BTPoint(x: 12750, y: 400)))
    #expect(destination == (cancel ? nil : state.panes[1].id))
    #expect(!overlay.isInteracting)
}

@Test(.macOSTestApplication) @MainActor func draggingCanScrollPastTheSelectedTabAndCancelBackToIt() {
    let view = TabbedPaneContentView(frame: NSRect(x: 0, y: 0, width: 330, height: 34))
    let ids = (0..<9).map { WindowID(rawValue: "scroll-\($0)") }
    var pane = TabbedPane()
    pane.tabs = ids
    pane.selected = ids[0]
    view.pane = pane
    view.previewDrag(order: ids, lifted: ids[0])
    for _ in 0..<12 { _ = view.scrollDrag(at: 285, lifted: ids[0]) }
    #expect(view.strip.visibleRange.contains(8))
    #expect(!view.strip.visibleRange.contains(0))
    for _ in 0..<12 { _ = view.scrollDrag(at: 35, lifted: ids[0]) }
    #expect(view.strip.visibleRange.contains(0))
    view.endDragPreview()
    #expect(view.strip.visibleRange == 0..<2)
}

@Test(.macOSTestApplication, arguments: [120.0, 240, 330, 1024], [0, 1, 9])
func tabbedStripFitsNarrowAndCrowdedPanes(width: Double, count: Int) {
    let strip = TabbedStripLayout(width: width, count: count, selectedIndex: count > 0 ? count - 1 : nil)
    if count > 0 { #expect(strip.visibleRange.contains(count - 1)) }
    for index in strip.visibleRange {
        let frame = strip.tabFrame(index)
        #expect(frame.minX >= 32 && frame.maxX <= strip.menuFrame.minX)
        #expect(strip.tabIndex(at: NSPoint(x: frame.midX, y: 17)) == index)
        #expect(frame.contains(strip.closeFrame(index)))
    }
    #expect(strip.tabIndex(at: NSPoint(x: strip.menuFrame.midX, y: 17)) == nil)
    #expect(strip.tabIndex(at: NSPoint(x: 40, y: -1)) == nil)
    #expect(strip.insertion(at: -20).index == strip.visibleRange.lowerBound)
    #expect(strip.insertion(at: width + 20).index == strip.visibleRange.upperBound)
}

@Test(.macOSTestApplication) @MainActor func tabbedPaneMenuListsEveryTabAndReflectsUndoAvailability() throws {
    _ = NSApplication.shared
    let overlay = TabbedOverlayController()
    defer { overlay.hide() }
    let bounds = BTRect(x: 12000, y: 0, width: 330, height: 500)
    let windows = (0..<9).map { index in
        WindowSnapshot(id: WindowID(rawValue: "menu-\(index)"), processIdentifier: 1,
                       title: index < 2 ? "Shared document — a full title that can exceed the menu width" : "Document \(index)",
                       frame: bounds, displayID: DisplayID(rawValue: "preview"))
    }
    var state = TabbedLayoutState()
    state.reconcile(windowIDs: windows.map(\.id), removed: [], focused: windows.last?.id)
    let pane = try #require(state.panes.first)
    overlay.refresh(state: state, bounds: bounds, windows: windows)
    let menu = overlay.menu(pane: pane, windowID: nil)
    let tabItems = Array(menu.items.dropFirst().prefix(windows.count))
    #expect(tabItems.map(\.title) == pane.tabs.map { id in windows.first { $0.id == id }?.title })
    #expect(tabItems.allSatisfy { $0.toolTip == $0.title })
    // Identical labels still carry distinct window actions, including a tab
    // hidden by the strip's overflow range.
    #expect(tabItems.filter { $0.title == windows[0].title }.count == 2)
    #expect(menu.item(withTitle: "Document 8")?.state == .on)
    #expect(menu.item(withTitle: "Undo Layout Change")?.isEnabled == false)
    let gallery = try #require(menu.item(withTitle: "Layout Gallery…"))
    #expect(gallery.submenu == nil)
    #expect(gallery.action != nil)
    var selected: WindowID?
    overlay.onIntent = { if case let .select(id) = $0 { selected = id } }
    for (index, item) in tabItems.enumerated() {
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        #expect(selected == pane.tabs[index])
    }
    overlay.refresh(state: state, bounds: bounds, windows: windows, canUndo: true)
    #expect(overlay.menu(pane: pane, windowID: nil).item(withTitle: "Undo Layout Change")?.isEnabled == true)
    #expect(overlay.menu(pane: pane, windowID: pane.selected).item(withTitle: "Move to Pane") == nil)
}

@Test(.macOSTestApplication) @MainActor func tabbedGlobalEscapeCancelsDragWithoutReleaseCommit() throws {
    _ = NSApplication.shared
    let bounds = BTRect(x: 12000, y: 0, width: 1000, height: 800)
    var state = TabbedLayoutState(preset: .columns)
    let id = WindowID(rawValue: "escape-drag")
    state.reconcile(windowIDs: [id], removed: [], focused: id)
    var globalHandler: (@MainActor (UInt16) -> Void)?
    var localHandler: (@MainActor (UInt16) -> Bool)?
    var removedMonitors = 0
    let overlay = TabbedOverlayController(
        addGlobalKeyMonitor: { handler in
            globalHandler = handler
            return NSObject()
        },
        addLocalKeyMonitor: { handler in
            localHandler = handler
            return NSObject()
        },
        removeMonitor: { _ in removedMonitors += 1 }
    )
    defer { overlay.hide() }
    overlay.refresh(state: state, bounds: bounds, windows: [])
    let view = try #require(NSApp.windows.compactMap(\.contentView).compactMap { $0 as? TabbedPaneView }.first { $0.pane.id == state.panes[0].id })
    let panel = try #require(view.window)
    var moves = 0
    overlay.onIntent = { intent in if case .move = intent { moves += 1 } }
    func event(_ type: NSEvent.EventType, point: BTPoint) throws -> NSEvent {
        let screen = NSPoint(x: point.x, y: NSScreen.screens.first!.frame.maxY - point.y)
        return try #require(NSEvent.mouseEvent(with: type, location: panel.convertPoint(fromScreen: screen), modifierFlags: [],
                                             timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    view.mouseDown(with: try event(.leftMouseDown, point: BTPoint(x: 12060, y: 17)))
    view.mouseDragged(with: try event(.leftMouseDragged, point: BTPoint(x: 12250, y: 400)))
    #expect(overlay.isInteracting)
    #expect(localHandler?(42) == false)

    globalHandler?(53)
    view.mouseUp(with: try event(.leftMouseUp, point: BTPoint(x: 12750, y: 400)))

    #expect(!overlay.isInteracting)
    #expect(moves == 0)
    #expect(removedMonitors == 2)
}

@Test(.macOSTestApplication, .enabled(if: ProcessInfo.processInfo.environment["BETTERTILE_TAB_PREVIEW_DIR"] != nil,
               "Requires an explicit Tabbed preview output directory."))
@MainActor func tabbedChromePreview() throws {
    // Render only our own views. No app launch, desktop capture, or input posting.
    let directory = try #require(ProcessInfo.processInfo.environment["BETTERTILE_TAB_PREVIEW_DIR"])
    _ = NSApplication.shared
    for (name, appearanceName) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let appearance = try #require(NSAppearance(named: appearanceName))
        let image = NSImage(size: NSSize(width: 760, height: 400))
        appearance.performAsCurrentDrawingAppearance {
            image.lockFocus()
            defer { image.unlockFocus() }
            NSColor.windowBackgroundColor.setFill()
            NSRect(x: 0, y: 0, width: 760, height: 400).fill()
            for (index, spec) in [(686.0, 3, 0), (330.0, 9, 8), (120.0, 9, 0), (330.0, 0, 0)].enumerated() {
                let (width, count, selected) = spec
                let height = count == 0 ? 170.0 : 34.0
                let view = TabbedPaneView(frame: NSRect(x: 0, y: 0, width: width, height: height))
                view.appearance = appearance
                view.active = true
                view.pane.tabs = (0..<count).map { WindowID(rawValue: "render-\($0)") }
                view.pane.selected = view.pane.tabs.isEmpty ? nil : view.pane.tabs[selected]
                view.titles = (0..<count).map { $0 == 0 ? "Project notes — Long document title" : "Document \($0 + 1)" }
                view.icons = (0..<count).map { NSImage(systemSymbolName: ["doc.text", "globe", "terminal"][$0 % 3], accessibilityDescription: nil) }
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    Issue.record("Could not render Tabbed preview")
                    continue
                }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let rendered = NSImage(size: view.bounds.size)
                rendered.addRepresentation(bitmap)
                rendered.draw(in: NSRect(x: 24, y: 370 - Double(index) * 55 - height, width: width, height: height),
                              from: .zero, operation: .sourceOver, fraction: 1)
            }
        }
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("tabbed-chrome-\(name).png"))
    }
}

@Test(.macOSTestApplication, .enabled(if: ProcessInfo.processInfo.environment["BETTERTILE_TAB_PREVIEW_DIR"] != nil,
               "Requires an explicit Tabbed preview output directory."))
@MainActor func tabbedFloatTargetPreview() throws {
    let directory = try #require(ProcessInfo.processInfo.environment["BETTERTILE_TAB_PREVIEW_DIR"])
    _ = NSApplication.shared
    let bounds = BTRect(x: 12000, y: 0, width: 1000, height: 800)
    let display = DisplayID(rawValue: "float-preview")

    func containsFloatLabel(_ view: NSView) -> Bool {
        if let label = view as? NSTextField, label.stringValue == "Float window" { return true }
        return view.subviews.contains(where: containsFloatLabel)
    }

    for (name, appearanceName) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        let appearance = try #require(NSAppearance(named: appearanceName))
        do {
            let id = WindowID(rawValue: "float-preview-\(name)")
            var state = TabbedLayoutState()
            state.reconcile(windowIDs: [id], removed: [], focused: id)
            let window = WindowSnapshot(id: id, processIdentifier: 1, title: "Float preview", frame: bounds, displayID: display)
            let ticks = ResizeDisplayLink(automatic: false)
            let overlay = TabbedOverlayController(dragTicks: ticks)
            defer { overlay.hide() }
            overlay.refresh(state: state, bounds: bounds, windows: [window])
            let paneView = try #require(NSApp.windows.compactMap(\.contentView).compactMap { $0 as? TabbedPaneView }.first { $0.pane.tabs.contains(id) })
            let panePanel = try #require(paneView.window)
            paneView.appearance = appearance

            func event(_ type: NSEvent.EventType, point: BTPoint) throws -> NSEvent {
                let screen = NSPoint(x: point.x, y: NSScreen.screens.first!.frame.maxY - point.y)
                return try #require(NSEvent.mouseEvent(with: type, location: panePanel.convertPoint(fromScreen: screen),
                                                      modifierFlags: [], timestamp: 0, windowNumber: panePanel.windowNumber,
                                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }

            paneView.mouseDown(with: try event(.leftMouseDown, point: BTPoint(x: 12060, y: 17)))
            paneView.mouseDragged(with: try event(.leftMouseDragged, point: BTPoint(x: 12250, y: 400)))
            ticks.fire()
            let floatPanel = try #require(NSApp.windows.first { $0.isVisible && containsFloatLabel($0.contentView ?? NSView()) })
            let floatView = try #require(floatPanel.contentView)
            floatPanel.appearance = appearance
            floatView.appearance = appearance
            guard let bitmap = floatView.bitmapImageRepForCachingDisplay(in: floatView.bounds) else {
                Issue.record("Could not render Float window target")
                continue
            }
            let image = NSImage(size: NSSize(width: 500, height: 180))
            appearance.performAsCurrentDrawingAppearance {
                image.lockFocus()
                NSColor.windowBackgroundColor.setFill()
                NSRect(x: 0, y: 0, width: 500, height: 180).fill()
                floatView.cacheDisplay(in: floatView.bounds, to: bitmap)
                let rendered = NSImage(size: floatView.bounds.size)
                rendered.addRepresentation(bitmap)
                rendered.draw(in: NSRect(x: 155, y: 66, width: floatView.bounds.width, height: floatView.bounds.height),
                              from: .zero, operation: .sourceOver, fraction: 1)
                image.unlockFocus()
            }
            let output = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try output.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("tabbed-float-target-\(name).png"))
        }
    }
}

@Test(.macOSTestApplication) @MainActor func tabbedCrowdedStripKeepsSelectedTabAccessibleInsidePane() throws {
    _ = NSApplication.shared
    let panel = NSPanel(contentRect: NSRect(x: 12000, y: 0, width: 330, height: 34),
                        styleMask: [.borderless], backing: .buffered, defer: false)
    let view = TabbedPaneView()
    view.pane.tabs = (0..<9).map { WindowID(rawValue: "crowded-\($0)") }
    view.pane.selected = view.pane.tabs.last
    view.titles = (0..<9).map { "Document \($0)" }
    panel.contentView = view
    view.updateAccessibility()
    let actions = try #require(view.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement })
    #expect(actions.contains { $0.accessibilityLabel() == "Document 8, selected" })
    #expect(actions.allSatisfy { panel.frame.contains($0.accessibilityFrame()) })
    let menu = try #require(actions.last)
    #expect(actions.dropLast().allSatisfy { !$0.accessibilityFrame().intersects(menu.accessibilityFrame()) })
}

@Test(.macOSTestApplication) @MainActor func tabbedCloseWaitsForReleaseAndCanBeCancelled() throws {
    _ = NSApplication.shared
    let panel = NSPanel(contentRect: NSRect(x: 12000, y: 0, width: 330, height: 34),
                        styleMask: [.borderless], backing: .buffered, defer: false)
    let overlay = TabbedOverlayController()
    let view = TabbedPaneView()
    let id = WindowID(rawValue: "close-test")
    view.owner = overlay
    view.pane.tabs = [id]
    view.pane.selected = id
    view.titles = ["Document"]
    panel.contentView = view
    view.updateAccessibility()
    let actions = try #require(view.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement })
    let close = try #require(actions.first { $0.accessibilityLabel() == "Close Document" })
    let frame = panel.convertFromScreen(close.accessibilityFrame())
    let point = NSPoint(x: frame.midX, y: frame.midY)
    func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                       windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    var closed: [WindowID] = []
    overlay.onIntent = { if case let .close(id) = $0 { closed.append(id) } }
    view.mouseDown(with: try event(.leftMouseDown, at: point))
    #expect(closed.isEmpty)
    view.mouseUp(with: try event(.leftMouseUp, at: NSPoint(x: 5, y: 5)))
    #expect(closed.isEmpty)
    view.mouseDown(with: try event(.leftMouseDown, at: point))
    view.mouseUp(with: try event(.leftMouseUp, at: point))
    #expect(closed == [id])
}

@Test(.macOSTestApplication) @MainActor func tabbedTabSelectsOnPressLikeNativeTabBars() throws {
    _ = NSApplication.shared
    let panel = NSPanel(contentRect: NSRect(x: 12000, y: 0, width: 330, height: 34),
                        styleMask: [.borderless], backing: .buffered, defer: false)
    let overlay = TabbedOverlayController()
    let view = TabbedPaneView()
    let first = WindowID(rawValue: "selection-first")
    let second = WindowID(rawValue: "selection-second")
    view.owner = overlay
    view.pane.tabs = [first, second]
    view.pane.selected = second
    view.titles = ["First", "Second"]
    panel.contentView = view
    defer { panel.orderOutForTesting() }

    func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                       windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    let firstTab = view.strip.tabFrame(0)
    let secondTab = view.strip.tabFrame(1)
    let firstClose = view.strip.closeFrame(0)
    let secondClose = view.strip.closeFrame(1)
    let press = NSPoint(x: firstTab.minX + 20, y: firstTab.midY)
    let releases = [
        NSPoint(x: 5, y: firstTab.midY),
        NSPoint(x: firstTab.midX, y: -1),
        NSPoint(x: firstClose.midX, y: firstClose.midY),
        NSPoint(x: secondTab.midX, y: secondTab.midY),
        NSPoint(x: secondClose.midX, y: secondClose.midY),
    ]
    var selections: [WindowID] = []
    overlay.onIntent = { intent in
        if case let .select(id) = intent { selections.append(id) }
    }

    // Like native tab bars, the press selects; where the release lands does
    // not cancel or repeat it, and a release on a close button closes nothing.
    var closes: [WindowID] = []
    overlay.onIntent = { intent in
        if case let .select(id) = intent { selections.append(id) }
        if case let .close(id) = intent { closes.append(id) }
    }
    for release in releases {
        view.mouseDown(with: try event(.leftMouseDown, at: press))
        #expect(selections.last == first)
        view.mouseUp(with: try event(.leftMouseUp, at: release))
    }
    #expect(selections == Array(repeating: first, count: releases.count))
    #expect(closes.isEmpty)
}

@Test(.macOSTestApplication) @MainActor func tabbedDragAtPaneLimitDoesNotOfferSplitButKeepsCenterMove() throws {
    _ = NSApplication.shared
    let bounds = BTRect(x: 12000, y: 0, width: 2400, height: 1800)
    let id = WindowID(rawValue: "pane-limit-drag")
    var state = TabbedLayoutState()
    state.reconcile(windowIDs: [id], removed: [], focused: id)
    let sourcePaneID = state.panes[0].id
    while state.panes.count < 12 {
        let frames = state.frames(in: bounds)
        func area(_ pane: TabbedPane) -> Double {
            guard let frame = frames[pane.id] else { return 0 }
            return frame.size.width * frame.size.height
        }
        let empty = state.panes.filter { $0.tabs.isEmpty }
        let target = empty.max { area($0) < area($1) } ?? state.panes[0]
        let targetFrame = try #require(frames[target.id])
        state.split(paneID: target.id, moving: id, edge: targetFrame.size.width >= targetFrame.size.height ? .right : .bottom)
        state.move(id, to: sourcePaneID)
    }
    #expect(state.panes.count == 12)

    let window = WindowSnapshot(id: id, processIdentifier: 1, title: "Pane limit", frame: bounds,
                               displayID: DisplayID(rawValue: "preview"))
    let ticks = ResizeDisplayLink(automatic: false)
    let overlay = TabbedOverlayController(dragTicks: ticks)
    defer { overlay.hide() }
    var intents: [TabbedUIIntent] = []
    overlay.onIntent = { intents.append($0) }
    overlay.refresh(state: state, bounds: bounds, windows: [window])
    let view = try #require(NSApp.windows.compactMap(\.contentView).compactMap { $0 as? TabbedPaneView }.first { $0.pane.tabs.contains(id) })
    let panel = try #require(view.window)
    let frames = state.frames(in: bounds)
    let sourceFrame = try #require(frames[sourcePaneID])

    func event(_ type: NSEvent.EventType, screenPoint point: BTPoint) throws -> NSEvent {
        let screen = NSPoint(x: point.x, y: NSScreen.screens.first!.frame.maxY - point.y)
        return try #require(NSEvent.mouseEvent(with: type, location: panel.convertPoint(fromScreen: screen),
                                              modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    func labels(in view: NSView) -> [String] {
        var values = (view as? NSTextField).map { [$0.stringValue] } ?? []
        for child in view.subviews { values += labels(in: child) }
        return values
    }

    let press = BTPoint(x: sourceFrame.minX + 60, y: sourceFrame.minY + 17)
    let intermediate = BTPoint(x: press.x + 20, y: press.y + 60)
    let edge = BTPoint(x: sourceFrame.maxX - 4, y: sourceFrame.minY + TabbedLayoutState.headerHeight + 120)
    view.mouseDown(with: try event(.leftMouseDown, screenPoint: press))
    view.mouseDragged(with: try event(.leftMouseDragged, screenPoint: intermediate))
    ticks.fire()
    view.mouseDragged(with: try event(.leftMouseDragged, screenPoint: edge))
    ticks.fire()
    #expect(!NSApp.windows.filter(\.isVisible).flatMap { labels(in: $0.contentView ?? NSView()) }.contains { $0.contains("Split") })
    view.mouseUp(with: try event(.leftMouseUp, screenPoint: edge))
    #expect(!intents.contains { if case .split = $0 { true } else { false } })

    intents.removeAll()
    let destination = try #require(state.panes.first { $0.id != sourcePaneID && (frames[$0.id]?.size.width ?? 0) > 100 })
    let destinationFrame = try #require(frames[destination.id])
    let center = BTPoint(x: destinationFrame.midX, y: destinationFrame.minY + TabbedLayoutState.headerHeight + 120)
    view.mouseDown(with: try event(.leftMouseDown, screenPoint: press))
    view.mouseDragged(with: try event(.leftMouseDragged, screenPoint: intermediate))
    ticks.fire()
    view.mouseDragged(with: try event(.leftMouseDragged, screenPoint: center))
    ticks.fire()
    view.mouseUp(with: try event(.leftMouseUp, screenPoint: center))
    guard case let .move(movedID, pane, index, _) = intents.last else {
        Issue.record("Center drag did not emit a move intent")
        return
    }
    #expect(movedID == id)
    #expect(pane == destination.id)
    #expect(index == nil)
}

@Test(.macOSTestApplication) @MainActor func tabbedEmptyPaneHasAccessibleDestinationAndLayoutActions() throws {
    _ = NSApplication.shared
    var state = TabbedLayoutState(preset: .focus)
    let a = WindowID(rawValue: "preview-a"), b = WindowID(rawValue: "preview-b")
    state.reconcile(windowIDs: [a, b], removed: [], focused: a)
    let overlay = TabbedOverlayController()
    defer { overlay.hide() }
    let display = DisplayID(rawValue: "preview")
    let bounds = BTRect(x: 12000, y: 0, width: 1200, height: 800)
    let windows = [
        WindowSnapshot(id: a, processIdentifier: 1, title: "Safari — Project notes", frame: bounds, displayID: display),
        WindowSnapshot(id: b, processIdentifier: 2, title: "Terminal", frame: bounds, displayID: display),
    ]
    var activated: UUID?
    overlay.onIntent = { intent in if case let .activate(id) = intent { activated = id } }
    overlay.refresh(state: state, bounds: bounds, windows: windows)
    let overlayWindows = NSApp.windows.filter { overlay.windowNumbers.contains($0.windowNumber) }
    let paneView = try #require(overlayWindows.compactMap(\.contentView).first { $0.accessibilityLabel() == "Pane 2, empty" })
    let children = try #require(paneView.accessibilityChildren())
    let actions = children.compactMap { $0 as? NSAccessibilityElement }
    #expect(children.contains { ($0 as? NSButton)?.title == "Choose Layout" })
    #expect(actions.allSatisfy { $0.isAccessibilityEnabled() })
    let activate = try #require(actions.first { $0.accessibilityLabel() == "Use pane 2 for new windows" })
    #expect(activate.accessibilityPerformPress())
    #expect(activated == state.panes[1].id)
    #expect(actions.contains { $0.accessibilityLabel() == "Pane 2 layout and tab actions" })

    // Optional visual QA artifact, drawn from BetterTile views only. This does
    // not capture the screen or any foreign window content.
    if let directory = ProcessInfo.processInfo.environment["BETTERTILE_TAB_PREVIEW_DIR"] {
        let image = NSImage(size: NSSize(width: 1200, height: 800))
        image.lockFocus()
        NSColor.darkGray.setFill()
        NSRect(x: 0, y: 0, width: 1200, height: 800).fill()
        for window in overlayWindows where window.frame.minX >= 12000 && window.frame.minX < 13200 {
            guard let view = window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            bitmap.draw(in: NSRect(x: window.frame.minX - 12000, y: window.frame.minY - (NSScreen.screens.first?.frame.maxY ?? 0) + 800,
                                  width: window.frame.width, height: window.frame.height))
        }
        image.unlockFocus()
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("tabbed-pane-preview.png"))
    }
}

@Test(.macOSTestApplication) func tabStripKeepsItsVisibleRangeWhenSelectingAVisibleTab() {
    let first = TabbedStripLayout(width: 500, count: 9, selectedIndex: 6)
    let visible = first.visibleRange
    #expect(visible.contains(6))
    // Selecting another visible tab must not scroll the strip under the pointer.
    for index in visible {
        let next = TabbedStripLayout(width: 500, count: 9, selectedIndex: index, startIndex: visible.lowerBound)
        #expect(next.visibleRange == visible)
    }
    // Selecting a hidden tab scrolls just far enough to show it.
    let after = TabbedStripLayout(width: 500, count: 9, selectedIndex: visible.upperBound, startIndex: visible.lowerBound)
    #expect(after.visibleRange.upperBound == visible.upperBound + 1)
}

@Test(.macOSTestApplication, arguments: [180.0, 420.0, 900.0])
func tabStripInsertionPointsMatchRenderedTabEdges(width: Double) {
    let strip = TabbedStripLayout(width: width, count: 12, selectedIndex: 5, startIndex: 3)
    for index in strip.visibleRange {
        let frame = strip.tabFrame(index)
        // Just inside a tab's leading or trailing half inserts at the edge drawn there.
        #expect(abs(strip.insertion(at: frame.minX + frame.width * 0.25).x - frame.minX) < 0.001)
        #expect(strip.insertion(at: frame.minX + frame.width * 0.25).index == index)
        #expect(abs(strip.insertion(at: frame.maxX - frame.width * 0.25).x - frame.maxX) < 0.001)
        #expect(strip.insertion(at: frame.maxX - frame.width * 0.25).index == index + 1)
        #expect(strip.tabIndex(at: NSPoint(x: frame.midX, y: frame.midY)) == index)
        #expect(frame.maxX <= strip.menuFrame.minX + 0.001)
    }
}

@Test(.macOSTestApplication) func tabStripStaysValidWhenNarrowerThanOneTab() {
    let strip = TabbedStripLayout(width: 60, count: 4, selectedIndex: 2)
    #expect(strip.visibleRange.count == 1)
    #expect(strip.visibleRange.contains(2))
    #expect(strip.hiddenCount == 3)
    #expect(strip.tabWidth >= 0)
    #expect(strip.insertion(at: 40).index >= strip.visibleRange.lowerBound)
}

@Test(.macOSTestApplication) @MainActor func tabbedDividersStayAdjustableWithVoiceOver() throws {
    _ = NSApplication.shared
    let bounds = BTRect(x: 12000, y: 0, width: 1000, height: 800)
    var state = TabbedLayoutState(preset: .columns)
    let id = WindowID(rawValue: "voiceover-divider")
    state.reconcile(windowIDs: [id], removed: [], focused: id)
    let overlay = TabbedOverlayController()
    defer { overlay.hide() }
    var adjustments: [Double] = []
    overlay.onIntent = { if case let .adjustDivider(_, delta) = $0 { adjustments.append(delta) } }
    overlay.refresh(state: state, bounds: bounds, windows: [])
    let slider = try #require(NSApp.windows.filter { overlay.windowNumbers.contains($0.windowNumber) }
        .compactMap { $0.contentView as? TabbedDividerAccessibilityView }.first)
    #expect(slider.accessibilityRole() == .slider)
    #expect(slider.window?.ignoresMouseEvents == true)
    #expect(slider.accessibilityPerformIncrement())
    #expect(slider.accessibilityPerformDecrement())
    #expect(adjustments == [0.05, -0.05])
}

@Test(.macOSTestApplication) @MainActor func tabStripFollowsLiveAccessibilityDisplayChanges() {
    _ = NSApplication.shared
    let view = TabbedPaneView(frame: NSRect(x: 0, y: 0, width: 300, height: 34))
    var reduceTransparency = false
    var increaseContrast = false
    view.displayOptions = { (reduceTransparency, increaseContrast) }
    view.refreshAppearance()
    #expect(view.showsGlass)
    reduceTransparency = true
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    #expect(!view.showsGlass)
    reduceTransparency = false
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    #expect(view.showsGlass)
    // Increase Contrast alone also selects the solid surface.
    increaseContrast = true
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    #expect(!view.showsGlass)
    increaseContrast = false
    view.refreshAppearance()
    #expect(view.showsGlass)
}

@Test(.macOSTestApplication) @MainActor func realClicksHitTheStripContentAboveTheGlass() throws {
    // Clicks are hit-tested, not forwarded: nothing may sit above the strip.
    _ = NSApplication.shared
    let panel = NSPanel(contentRect: NSRect(x: 12000, y: 0, width: 330, height: 34),
                        styleMask: [.borderless], backing: .buffered, defer: false)
    let view = TabbedPaneView()
    panel.contentView = view
    view.layoutSubtreeIfNeeded()
    view.content.layoutSubtreeIfNeeded()
    for x in stride(from: 4.0, to: 330.0, by: 40) {
        let point = view.convert(NSPoint(x: x, y: 17), to: view.superview)
        if view.content.addButton.frame.contains(NSPoint(x: x, y: 17)) {
            #expect(view.hitTest(point) === view.content.addButton)
        } else {
            #expect(view.hitTest(point) is TabbedPaneContentView)
        }
    }
}

@Test(.macOSTestApplication) @MainActor func tabStripsFollowALiveDividerResize() throws {
    _ = NSApplication.shared
    let bounds = BTRect(x: 12000, y: 0, width: 1000, height: 800)
    var state = TabbedLayoutState(preset: .columns)
    let left = WindowID(rawValue: "live-left"), right = WindowID(rawValue: "live-right")
    state.reconcile(windowIDs: [left], removed: [], focused: left)
    state.activatePane(state.panes[1].id)
    state.reconcile(windowIDs: [left, right], removed: [], focused: nil)
    let overlay = TabbedOverlayController()
    defer { overlay.hide() }
    overlay.refresh(state: state, bounds: bounds, windows: [])
    func stripFrames() -> [NSRect] {
        NSApp.windows.filter { overlay.windowNumbers.contains($0.windowNumber) && $0.isVisible && $0.contentView is TabbedPaneView }.map(\.frame).sorted { $0.minX < $1.minX }
    }
    let before = stripFrames()
    #expect(before.count == 2)
    var moved = state
    let divider = try #require(moved.dividers(in: bounds).first?.branchID)
    let adjusted = moved.adjustDivider(divider, by: 0.1, in: bounds)
    #expect(adjusted)
    overlay.refreshResize(state: moved, bounds: bounds)
    let after = stripFrames()
    #expect(after.count == 2)
    #expect(abs(after[0].width - (before[0].width + 100)) < 0.5)
    #expect(abs(after[1].minX - (before[1].minX + 100)) < 0.5)
}

@Test(.macOSTestApplication) @MainActor func sharedCurtainRequiresAnExplicitValidatedSelectedAnchor() {
    _ = NSApplication.shared
    let first = WindowID(rawValue: "shared-first"), second = WindowID(rawValue: "shared-second")
    var state = TabbedLayoutState(preset: .columns)
    state.reconcile(windowIDs: [first], removed: [], focused: first)
    state.activatePane(state.panes[1].id)
    state.reconcile(windowIDs: [first, second], removed: [], focused: second)
    var curtains: [NSPanel] = []
    let overlay = TabbedOverlayController(orderPanel: { panel, mode, _ in
        if mode == .below { curtains.append(panel) }
    })
    defer { overlay.hide() }
    let bounds = BTRect(x: 12000, y: 0, width: 1000, height: 800)
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: [first: 7, second: 8])
    #expect(curtains.isEmpty)
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: [first: 7], curtainAnchorWindowNumber: 7)
    #expect(curtains.isEmpty)
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: [first: 7, second: 8], curtainAnchorWindowNumber: 99)
    #expect(curtains.isEmpty)
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: [first: 7, second: 8], curtainAnchorWindowNumber: 8)
    #expect(curtains.count == 1)
}

/// Right after an application activates, the window order can read back stale
/// for a moment. With the same selection the curtain stays in place instead
/// of exposing every hidden tab, and the caller is asked to verify again.
@Test(.macOSTestApplication) @MainActor func curtainStaysWhileTheOrderIsBrieflyUnreadable() throws {
    _ = NSApplication.shared
    let bounds = BTRect(x: 14000, y: 0, width: 1000, height: 800)
    let first = WindowID(rawValue: "stay-first"), second = WindowID(rawValue: "stay-second")
    var state = TabbedLayoutState(preset: .columns)
    state.reconcile(windowIDs: [first, second], removed: [], focused: first)
    let targets = (0..<2).map { _ in
        NSPanel(contentRect: CoordinateConverter.toAppKit(bounds, mainScreenFrame: NSScreen.screens.first!.frame),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    }
    defer { targets.forEach { $0.orderOutForTesting() } }
    targets.forEach { $0.orderFrontForTesting() }
    let numbers = [first: targets[0].windowNumber, second: targets[1].windowNumber]
    var curtain: NSPanel?
    let overlay = TabbedOverlayController(orderPanel: { panel, mode, number in
        if mode == .below { curtain = panel }
        panel.order(mode, relativeTo: number)
    })
    defer { overlay.hide() }
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: numbers,
                    curtainAnchorWindowNumber: numbers[first])
    let shown = try #require(curtain)
    #expect(shown.isVisible)
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: numbers,
                    curtainAnchorWindowNumber: nil)
    #expect(shown.isVisible)
    #expect(overlay.needsCurtainVerification)
    // A selection change with a briefly unreadable order keeps it too.
    state.select(second)
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: numbers,
                    curtainAnchorWindowNumber: nil)
    #expect(shown.isVisible)
    // A missing exact identity still hides it.
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: [second: 0],
                    curtainAnchorWindowNumber: nil)
    #expect(!shown.isVisible)
}

/// An order that stays unreadable can mean a floating window failed to
/// rise above the selected tabs. The curtain gives way after a few checks
/// instead of covering that window indefinitely.
@Test(.macOSTestApplication) @MainActor func curtainGivesWayWhenTheOrderStaysUnreadable() throws {
    _ = NSApplication.shared
    let bounds = BTRect(x: 15000, y: 0, width: 1000, height: 800)
    let first = WindowID(rawValue: "hold-first"), second = WindowID(rawValue: "hold-second")
    var state = TabbedLayoutState(preset: .columns)
    state.reconcile(windowIDs: [first, second], removed: [], focused: first)
    let targets = (0..<2).map { _ in
        NSPanel(contentRect: CoordinateConverter.toAppKit(bounds, mainScreenFrame: NSScreen.screens.first!.frame),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    }
    defer { targets.forEach { $0.orderOutForTesting() } }
    targets.forEach { $0.orderFrontForTesting() }
    let numbers = [first: targets[0].windowNumber, second: targets[1].windowNumber]
    var curtain: NSPanel?
    let overlay = TabbedOverlayController(orderPanel: { panel, mode, number in
        if mode == .below { curtain = panel }
        panel.order(mode, relativeTo: number)
    })
    defer { overlay.hide() }
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: numbers,
                    curtainAnchorWindowNumber: numbers[first])
    let shown = try #require(curtain)
    for _ in 0..<TabbedOverlayController.maximumCurtainHolds {
        overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: numbers,
                        curtainAnchorWindowNumber: nil)
        #expect(shown.isVisible)
    }
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: numbers,
                    curtainAnchorWindowNumber: nil)
    #expect(!shown.isVisible)
    #expect(!overlay.needsCurtainVerification)
    // Without a window inventory the caller releases a held curtain at once.
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: numbers,
                    curtainAnchorWindowNumber: numbers[first])
    overlay.refresh(state: state, bounds: bounds, windows: [], selectedWindowNumbers: numbers,
                    curtainAnchorWindowNumber: nil)
    #expect(shown.isVisible && overlay.needsCurtainVerification)
    overlay.releaseUnverifiedCurtain()
    #expect(!shown.isVisible && !overlay.needsCurtainVerification)
}

/// Tabs fit their titles and pack from the leading edge, so a short title
/// does not leave a wide empty tab.
@Test(.macOSTestApplication) func contentFittedTabsKeepTheirOwnWidthsWhenTheyFit() {
    let strip = TabbedStripLayout(width: 1000, count: 3, selectedIndex: 0, preferredWidths: [100, 180, 140])
    #expect(strip.visibleRange == 0..<3 && strip.hiddenCount == 0)
    #expect(strip.tabFrame(0).width == 100 && strip.tabFrame(1).width == 180 && strip.tabFrame(2).width == 140)
    #expect(strip.tabFrame(0).minX == 32 && strip.tabFrame(1).minX == 132 && strip.tabFrame(2).minX == 312)
    // Very long titles stop at the maximum; very short ones at the minimum.
    let clamped = TabbedStripLayout(width: 1000, count: 2, selectedIndex: 0, preferredWidths: [10, 900])
    #expect(clamped.tabFrame(0).width == 88)
    #expect(clamped.tabFrame(1).width == 200)
}

/// When tabs do not fit, they compress toward the minimum before any tab is
/// hidden, and they still fill exactly the available space.
@Test(.macOSTestApplication) func contentFittedTabsCompressBeforeHiding() {
    let width = 500.0
    let strip = TabbedStripLayout(width: width, count: 4, selectedIndex: 3, preferredWidths: [200, 200, 120, 160])
    let available = strip.addFrame.minX - 32
    #expect(strip.hiddenCount == 0)
    let widths = strip.visibleRange.map { strip.tabFrame($0).width }
    #expect(abs(widths.reduce(0, +) - available) < 0.001)
    #expect(widths.allSatisfy { $0 >= 88 - 0.001 })
    // A wider title stays wider after compression.
    #expect(widths[0] > widths[2])
    // Insertion points sit on the drawn tab edges.
    for index in strip.visibleRange {
        let frame = strip.tabFrame(index)
        #expect(abs(strip.insertion(at: frame.minX + 5).x - frame.minX) < 0.001)
        #expect(strip.insertion(at: frame.maxX - 5).index == index + 1)
        #expect(strip.tabIndex(at: NSPoint(x: frame.midX, y: 17)) == index)
    }
    // Too many tabs for the minimum width: the extras hide behind the menu.
    let crowded = TabbedStripLayout(width: width, count: 9, selectedIndex: 8, preferredWidths: Array(repeating: 150, count: 9))
    #expect(crowded.hiddenCount > 0 && crowded.visibleRange.contains(8))
    #expect(crowded.tabFrame(crowded.visibleRange.upperBound - 1).maxX <= crowded.menuFrame.minX + 0.001)
}

/// A dragged real window joins a pane through its tab strip, at the drawn
/// tab edge nearest the pointer, or anywhere in an empty pane. A pane's
/// content is not a strip target.
@Test(.macOSTestApplication) @MainActor func tabDropZoneFindsTheStripIndexAndEmptyPanes() throws {
    _ = NSApplication.shared
    let a = WindowID(rawValue: "zone-a"), b = WindowID(rawValue: "zone-b"), x = WindowID(rawValue: "zone-x")
    var state = TabbedLayoutState(preset: .columns)
    state.reconcile(windowIDs: [a, b], removed: [], focused: a)
    let bounds = BTRect(x: 12000, y: 100, width: 1600, height: 800)
    let overlay = TabbedOverlayController()
    defer { overlay.hide() }
    overlay.refresh(state: state, bounds: bounds, windows: [])
    let tabbed = state.panes[0], empty = state.panes[1]
    let frames = state.frames(in: bounds)
    let frame = try #require(frames[tabbed.id]), emptyFrame = try #require(frames[empty.id])
    let view = try #require(NSApp.windows.compactMap(\.contentView).compactMap { $0 as? TabbedPaneView }
        .first { $0.pane.id == tabbed.id })
    let y = frame.minY + TabbedLayoutState.headerHeight / 2
    let middle = frame.minX + view.strip.tabFrame(1).minX

    for (pointX, index) in [(frame.minX + 33, 0), (middle + 1, 1), (frame.maxX - 20, 2)] {
        let zone = try #require(overlay.tabDropZone(at: BTPoint(x: pointX, y: y), dragging: x))
        #expect(zone.paneID == tabbed.id && zone.index == index && zone.paneFrame == frame)
        let indicator = try #require(zone.indicator)
        let edge = frame.minX + view.strip.insertion(at: pointX - frame.minX).x
        #expect(abs(indicator.midX - edge) < 0.001)
        #expect(indicator.minY >= frame.minY && indicator.maxY <= frame.minY + TabbedLayoutState.headerHeight)
    }
    // The pane's own tab counts once: its last edge is the last index.
    #expect(overlay.tabDropZone(at: BTPoint(x: frame.maxX - 20, y: y), dragging: a)?.index == 1)
    #expect(overlay.tabDropZone(at: BTPoint(x: frame.midX, y: frame.midY), dragging: x) == nil)
    let emptyZone = try #require(overlay.tabDropZone(at: BTPoint(x: emptyFrame.midX, y: emptyFrame.midY), dragging: x))
    #expect(emptyZone == TabbedDropZone(paneID: empty.id, index: nil, paneFrame: emptyFrame, indicator: nil))
    #expect(overlay.tabDropZone(at: BTPoint(x: bounds.minX - 50, y: y), dragging: x) == nil)

    // A pane's only tab over its own strip would change nothing.
    state.move(b, to: empty.id)
    overlay.refresh(state: state, bounds: bounds, windows: [])
    let lone = BTPoint(x: emptyFrame.midX, y: emptyFrame.minY + TabbedLayoutState.headerHeight / 2)
    #expect(overlay.tabDropZone(at: lone, dragging: b) == nil)
    #expect(overlay.tabDropZone(at: lone, dragging: a)?.paneID == empty.id)
}


/// While a pane waits for a click on a window BetterTile asked an app to open, only that pane's panel
/// drops below the window, so the window is visible and clickable; the other pane keeps its order.
@Test(.macOSTestApplication) @MainActor func tabbedRequestPaneMovesBelowTheArrivedWindow() throws {
    _ = NSApplication.shared
    let state = TabbedLayoutState(preset: .columns)
    var ordered: [(NSPanel, NSWindow.OrderingMode, Int)] = []
    let overlay = TabbedOverlayController(orderPanel: { ordered.append(($0, $1, $2)) })
    defer { overlay.hide() }
    let bounds = BTRect(x: 12000, y: 100, width: 1000, height: 800)
    overlay.refresh(state: state, bounds: bounds, windows: [])
    let pane = state.panes[1].id
    overlay.setPaneRequestStatus(PaneRequestStatus(requestID: UUID(), paneID: pane, appName: "Safari",
        kind: .awaitingClick([PaneRequestWindow(id: WindowID(rawValue: "new"), title: "Start Page")])))
    ordered.removeAll()
    overlay.revealRequestWindow(number: 4242)
    let (panel, mode, number) = try #require(ordered.last)
    #expect(mode == .below && number == 4242)
    #expect(panel.level == .normal)
    #expect((panel.contentView as? TabbedPaneView)?.pane.id == pane)
    // A refresh keeps the request pane below the window; the other empty pane stays floating.
    ordered.removeAll()
    overlay.refresh(state: state, bounds: bounds, windows: [])
    #expect(ordered.contains { $0.0 === panel && $0.1 == .below && $0.2 == 4242 })
    #expect(panel.level == .normal)
    overlay.revealRequestWindow(number: nil)
    #expect(panel.level == .floating)
}

/// Records ordering without showing a window or taking focus.
@MainActor private final class RevealOrderPanel: NSPanel {
    var shown = false
    var orders: [String] = []
    override var isVisible: Bool { shown }
    override var isKeyWindow: Bool { false }
    override func orderFrontRegardless() { shown = true; orders.append("front") }
    override func orderOut(_ sender: Any?) { shown = false; orders.append("out") }
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        shown = place != .out
        orders.append("\(place == .above ? "above" : place == .below ? "below" : "out") \(otherWin)")
    }
}

@MainActor private final class RequestRevealFixture {
    var panels: [RevealOrderPanel] = []
    var overlay: TabbedOverlayController!
    var state = TabbedLayoutState(preset: .columns)
    let bounds = BTRect(x: 12000, y: 100, width: 1000, height: 800)
    let a = WindowID(rawValue: "reveal-a"), b = WindowID(rawValue: "reveal-b")
    let paneID: UUID

    /// Pane 2 shows `b`. With `anchored`, the model validated both selected windows' numbers, so the
    /// strip sits at the normal level above `b` (1002). Without, the strip floats and a focused
    /// window over pane 2 hides it.
    init(anchored: Bool) throws {
        _ = NSApplication.shared
        state.reconcile(windowIDs: [a, b], removed: [], focused: a)
        paneID = state.panes[1].id
        state.move(b, to: paneID)
        overlay = TabbedOverlayController(panelFactory: { [unowned self] in
            let panel = RevealOrderPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panels.append(panel)
            return panel
        })
        let paneFrame = try #require(state.frames(in: bounds)[paneID])
        overlay.refresh(state: state, bounds: bounds, windows: [], obscuringFrames: anchored ? [] : [paneFrame],
                        selectedWindowNumbers: anchored ? [a: 1001, b: 1002] : [:])
    }

    func panel() throws -> RevealOrderPanel {
        try #require(panels.first { ($0.contentView as? TabbedPaneView)?.pane.id == paneID })
    }

    func request(_ kind: PaneRequestStatus.Kind = .awaitingClick([PaneRequestWindow(id: WindowID(rawValue: "new"), title: "Start Page")])) -> PaneRequestStatus {
        PaneRequestStatus(requestID: UUID(), paneID: paneID, appName: "Safari", kind: kind)
    }
}

/// Ending a request reveal puts the pane's strip back where the last refresh ordered it at once:
/// above its selected tab at the normal level, or floating and hidden under the focused window.
/// Before, it floated in front of every window until the next refresh, or, when only the status
/// was cleared, stayed below the request window.
@Test(.macOSTestApplication, arguments: [true, false], ["reveal", "status", "next request"]) @MainActor
func tabbedRequestRevealEndRestoresThePaneOrderAtOnce(anchored: Bool, ending: String) throws {
    let fixture = try RequestRevealFixture(anchored: anchored)
    defer { fixture.overlay.hide() }
    let overlay = fixture.overlay!
    let panel = try fixture.panel()
    overlay.setPaneRequestStatus(fixture.request())
    overlay.revealRequestWindow(number: 4242)
    #expect(panel.level == .normal && panel.orders.last == "below 4242")
    panel.orders.removeAll()
    func expectRestored(_ step: String) {
        if anchored {
            #expect(panel.level == .normal, "\(step)")
            #expect(panel.orders.last == "above 1002", "\(step): \(panel.orders)")
            #expect(!panel.orders.contains("front"), "\(step): \(panel.orders)")
        } else {
            #expect(panel.level == .floating, "\(step)")
            #expect(!panel.isVisible, "\(step): \(panel.orders)")
        }
    }
    switch ending {
    case "reveal":
        // BetterTileModel.cancelPaneApplicationRequest ends the reveal, then clears the status.
        overlay.revealRequestWindow(number: nil)
        expectRestored("reveal ended")
        overlay.setPaneRequestStatus(nil)
        expectRestored("status cleared")
    case "status":
        overlay.setPaneRequestStatus(nil)
        expectRestored("status cleared")
    default:
        // A new request in the same pane does not keep the previous request's reveal.
        overlay.setPaneRequestStatus(fixture.request(.opening(launching: false)))
        expectRestored("next request")
        panel.orders.removeAll()
        overlay.revealRequestWindow(number: 4242)
        #expect(panel.level == .normal && panel.orders.last == "below 4242")
    }
}

/// The reveal ends after the anchor's window closed: the replacement tab is not verified yet, so
/// the strip floats instead of joining the stack beside a closed window.
@Test(.macOSTestApplication) @MainActor func tabbedRequestRevealEndDropsAClosedAnchor() throws {
    let fixture = try RequestRevealFixture(anchored: true)
    defer { fixture.overlay.hide() }
    let panel = try fixture.panel()
    fixture.overlay.setPaneRequestStatus(fixture.request())
    fixture.overlay.revealRequestWindow(number: 4242)
    fixture.overlay.removeUnavailableWindows([fixture.b])
    panel.orders.removeAll()
    fixture.overlay.revealRequestWindow(number: nil)
    #expect(panel.level == .floating)
    #expect(!panel.orders.contains("above 1002"), "\(panel.orders)")
}

/// A reveal that ends while the overlay is hidden or suspended for a Space change orders nothing;
/// the next refresh orders the strip.
@Test(.macOSTestApplication, arguments: ["hide", "space change"]) @MainActor
func tabbedRequestRevealEndOrdersNothingWhileHiddenOrSuspended(_ lifecycle: String) throws {
    let fixture = try RequestRevealFixture(anchored: true)
    defer { fixture.overlay.hide() }
    let overlay = fixture.overlay!
    let panel = try fixture.panel()
    overlay.setPaneRequestStatus(fixture.request())
    overlay.revealRequestWindow(number: 4242)
    if lifecycle == "hide" { overlay.hide() } else { overlay.prepareForSpaceChange() }
    let shown = panel.isVisible
    panel.orders.removeAll()
    overlay.revealRequestWindow(number: nil)
    overlay.setPaneRequestStatus(nil)
    #expect(panel.orders.isEmpty, "\(panel.orders)")
    #expect(panel.isVisible == shown)
    overlay.refresh(state: fixture.state, bounds: fixture.bounds, windows: [],
                    selectedWindowNumbers: [fixture.a: 1001, fixture.b: 1002])
    #expect(panel.level == .normal && panel.orders.last == "above 1002")
}


@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func slotOnlyRefreshKeepsPendingTabDrag(resizing: Bool) throws {
    _ = NSApplication.shared
    let ids = (0..<4).map { WindowID(rawValue: "return-drag-\($0)") }
    var state = TabbedLayoutState()
    state.reconcile(windowIDs: ids, removed: [], focused: ids[0])
    state.stepAway(ids[3])
    let bounds = BTRect(x: 12000, y: 0, width: 800, height: 600)
    let ticks = ResizeDisplayLink(automatic: false)
    let overlay = TabbedOverlayController(dragTicks: ticks)
    defer { overlay.hide() }
    overlay.refresh(state: state, bounds: bounds, windows: [])
    let view = try #require(NSApp.windows.compactMap(\.contentView).compactMap { $0 as? TabbedPaneView }.first { $0.pane.id == state.panes[0].id })
    view.layoutSubtreeIfNeeded()
    let panel = try #require(view.window)
    func event(_ type: NSEvent.EventType, x: Double) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 17), modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    var moved = false
    overlay.onIntent = { if case .move = $0 { moved = true } }
    view.mouseDown(with: try event(.leftMouseDown, x: 80))
    view.mouseDragged(with: try event(.leftMouseDragged, x: 650))
    ticks.fire()
    try #require(overlay.isInteracting)
    state.removeClosedWindow(ids[3])
    if resizing { overlay.refreshResize(state: state, bounds: bounds) }
    else { overlay.refresh(state: state, bounds: bounds, windows: []) }
    #expect(overlay.isInteracting)
    #expect(view.content.previewOrder == [ids[1], ids[2], ids[0]])
    view.mouseUp(with: try event(.leftMouseUp, x: 650))
    #expect(moved && overlay.isDropPending)
}

@Test(.macOSTestApplication, arguments: [false, true])
@MainActor func tabIconsFollowTheLastTabForEachApplication(retainedDesktop: Bool) throws {
    _ = NSApplication.shared
    let bounds = BTRect(x: 12000, y: 0, width: 800, height: 600)
    let windows = ["shared", "shared", "missing", "survivor"].enumerated().map { index, bundle in
        WindowSnapshot(id: WindowID(rawValue: "tab-\(index)"), processIdentifier: 1,
                       bundleIdentifier: bundle, frame: bounds, displayID: DisplayID(rawValue: "fixture"))
    }
    weak var shared: NSImage?
    var loads: [String: Int] = [:]
    let overlay = TabbedOverlayController(loadApplicationIcon: { bundle in
        loads[bundle, default: 0] += 1
        if bundle == "missing", loads[bundle] == 1 { return nil }
        let icon = NSImage(size: NSSize(width: 32, height: 32))
        if bundle == "shared" { shared = icon }
        return icon
    }, panelFactory: {
        UnconstrainedTabbedTestPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
    })
    defer { overlay.hide() }
    @discardableResult func refresh(_ remaining: [WindowSnapshot]) -> TabbedLayoutState {
        var state = TabbedLayoutState()
        state.reconcile(windowIDs: remaining.map(\.id), removed: [], focused: remaining.first?.id)
        overlay.refresh(state: state, bounds: bounds, windows: windows)
        return state
    }
    autoreleasepool {
        refresh(windows)
        _ = refresh(Array(windows.dropFirst()))
    }
    #expect(shared != nil)
    #expect(loads == ["shared": 1, "missing": 1, "survivor": 1])
    autoreleasepool {
        if retainedDesktop {
            overlay.removeUnavailableWindows([windows[1].id, windows[2].id])
        } else {
            refresh([windows[3]])
        }
    }
    #expect(shared == nil)
    let restored = refresh(windows)
    #expect(loads == ["shared": 2, "missing": 2, "survivor": 1])
    let pane = try #require(restored.panes.first)
    let menu = overlay.menu(pane: pane, windowID: nil)
    #expect(menu.item(withTitle: "missing")?.image?.size == NSSize(width: 16, height: 16))
}
