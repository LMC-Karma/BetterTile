import AppKit
import BetterTileCore
import Testing
@testable import BetterTileMacOS

/// Never ordered on screen. Display only dirty AppKit backing layers, rather
/// than cacheDisplay(), which forces a draw even when the view is clean.
@MainActor private final class PaneRedrawFixture {
    let window: NSWindow
    let view: TabbedPaneView
    var content: TabbedPaneContentView { view.content }
    let ids = (0..<3).map { WindowID(rawValue: "redraw-\($0)") }

    init(empty: Bool = true, presentation: TabbedStripPresentation = .autoHide, glass: Bool = true) {
        _ = NSApplication.shared
        let size = NSSize(width: 800, height: empty ? 600 : presentation.barHeight)
        window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 40000, y: 40000), size: size),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view = TabbedPaneView(frame: NSRect(origin: .zero, size: size))
        view.presentation = presentation
        view.displayOptions = { (false, false) }
        view.overlayAppearance.useLiquidGlass = glass
        view.reduceMotion = { false }
        if !empty {
            var pane = TabbedPane()
            pane.tabs = ids
            pane.selected = ids[0]
            view.pane = pane
            view.titles = ["Alpha", "Gamma", "Notes"]
        }
        window.contentView = view
        flush()
    }

    func flush() { Self.flush(view) }

    static func flush(_ view: TabbedPaneView) {
        view.layoutSubtreeIfNeeded()
        func display(_ node: NSView) {
            node.layer?.displayIfNeeded()
            for child in node.subviews { display(child) }
        }
        display(view)
        CATransaction.flush()
    }

    func move(_ point: NSPoint, type: NSEvent.EventType = .mouseMoved) throws {
        let location = content.convert(point, to: nil)
        let event = try #require(type == .mouseExited
            ? NSEvent.enterExitEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)
            : NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        if type == .mouseExited { content.mouseExited(with: event) }
        else { content.mouseMoved(with: event) }
        flush()
    }
}

@MainActor private extension PaneRedrawFixture {
    /// Reads cached layer pixels without asking AppKit to draw the view again.
    func pixels(_ node: NSView? = nil) throws -> Data {
        let node = node ?? content
        let width = Int(node.bounds.width), height = Int(node.bounds.height)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        try #require(node.layer).render(in: context)
        return Data(bytes: try #require(context.data), count: height * context.bytesPerRow)
    }

    func expectFreshCache(sourceLocation: SourceLocation = #_sourceLocation) throws {
        let cached = try pixels()
        content.needsDisplay = true
        flush()
        #expect(try pixels() == cached, "Cached contents must match a full redraw", sourceLocation: sourceLocation)
    }
}

@Test(.macOSTestApplication, arguments: TabbedStripPresentation.allCases) @MainActor
func tabbedPaneRedrawOnlyChangedHoverTargets(presentation: TabbedStripPresentation) throws {
    let fixture = PaneRedrawFixture(empty: false, presentation: presentation)
    defer { fixture.window.close() }
    let content = fixture.content
    let strip = content.strip
    let a = fixture.ids[1], b = fixture.ids[2]
    let tab = NSPoint(x: strip.tabFrame(1).minX + 10, y: strip.height / 2)
    let close = NSPoint(x: strip.closeFrame(1).midX, y: strip.height / 2)
    let other = NSPoint(x: strip.tabFrame(2).minX + 10, y: strip.height / 2)
    let menu = NSPoint(x: strip.menuFrame.midX, y: strip.height / 2)
    let badge = NSPoint(x: 15, y: strip.height / 2)

    func change(_ point: NSPoint, tabs: Set<WindowID> = [], exit: Bool = false) throws {
        let before = content.drawCount
        let tabBefore = content.tabDrawCounts
        try fixture.move(point, type: exit ? .mouseExited : .mouseMoved)
        #expect(content.drawCount == before)
        for id in fixture.ids {
            #expect(content.tabDrawCounts[id, default: 0] - tabBefore[id, default: 0] == (tabs.contains(id) ? 1 : 0))
        }
        try fixture.expectFreshCache()
    }

    try change(tab, tabs: [a])
    for i in 0..<8 { try change(NSPoint(x: tab.x + Double(i % 4), y: tab.y)) }
    try change(close, tabs: [a])
    try change(close)
    try change(other, tabs: [a, b])
    try change(badge, tabs: [b])
    // The menu mark and the count draw on layers of their own.
    try change(menu)
    try change(NSPoint(x: menu.x + 1, y: menu.y))
    try change(badge)
    try change(badge, exit: true)
    try change(tab, tabs: [a])
    try change(tab, tabs: [a], exit: true)
    try change(tab, exit: true)
}

@Test(.macOSTestApplication) @MainActor func tabbedPaneRedrawAppearanceAndContentChangesStayFresh() throws {
    let fixture = PaneRedrawFixture(empty: false)
    defer { fixture.window.close() }
    let content = fixture.content
    fixture.view.appearance = NSAppearance(named: .aqua)
    fixture.flush()
    let light = try fixture.pixels()
    let before = content.drawCount
    let tabs = content.tabDrawCounts
    fixture.view.appearance = NSAppearance(named: .darkAqua)
    fixture.flush()
    #expect(content.drawCount > before)
    #expect(fixture.ids.allSatisfy { content.tabDrawCounts[$0, default: 0] > tabs[$0, default: 0] })
    #expect(try fixture.pixels() != light)
    try fixture.expectFreshCache()

    let numbered = content.drawCount
    content.number = 7
    fixture.flush()
    #expect(content.drawCount == numbered + 1)
    try fixture.expectFreshCache()
    content.pane = TabbedPane()
    fixture.view.setChromeSize(NSSize(width: 800, height: 600))
    fixture.flush()
    try fixture.expectFreshCache()
}

@Test(.macOSTestApplication, arguments: [TabbedStripPresentation.alwaysVisible, .compact])
@MainActor func unchangedTabbedRefreshKeepsRenderedTabs(presentation: TabbedStripPresentation) throws {
    _ = NSApplication.shared
    var panels: [UnconstrainedTabbedTestPanel] = []
    let overlay = TabbedOverlayController(panelFactory: {
        let panel = UnconstrainedTabbedTestPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                                 backing: .buffered, defer: false)
        panels.append(panel)
        return panel
    })
    defer { overlay.hide() }
    let bounds = BTRect(x: 40000, y: 0, width: 800, height: 600)
    var windows = (0..<3).map { index in
        WindowSnapshot(id: WindowID(rawValue: "refresh-\(index)"), processIdentifier: 1,
                       title: "Document \(index)", frame: bounds, displayID: DisplayID(rawValue: "test"))
    }
    var state = TabbedLayoutState()
    state.setPresentation(presentation)
    state.reconcile(windowIDs: windows.map(\.id), removed: [], focused: windows[0].id)
    func refresh() {
        overlay.refresh(state: state, bounds: bounds, windows: windows)
        for panel in panels {
            if let view = panel.contentView as? TabbedPaneView { PaneRedrawFixture.flush(view) }
        }
    }
    refresh()
    refresh()
    let view = try #require(panels.compactMap { $0.contentView as? TabbedPaneView }.first)
    let content = view.content
    let before = content.drawCount
    let tabs = content.tabDrawCounts
    try #require(before > 0 && tabs.count == 3)
    for _ in 0..<3 { refresh() }
    #expect(content.drawCount == before)
    #expect(content.tabDrawCounts == tabs)

    windows[0].title = "Renamed document"
    refresh()
    #expect(content.titles.first == "Renamed document")
    #expect(content.drawCount == before)
    #expect(content.tabDrawCounts[windows[0].id, default: 0] > tabs[windows[0].id, default: 0])

    // An incoming tab uses its other pane's title until the drop commits.
    let incoming = WindowID(rawValue: "incoming")
    windows.append(WindowSnapshot(id: incoming, processIdentifier: 2, title: "Short", frame: bounds,
                                  displayID: windows[0].displayID))
    refresh()
    content.reduceMotion = { true }
    view.previewDrag(order: [incoming] + view.pane.tabs, lifted: incoming)
    refresh()
    let previous = view.strip.tabFrame(1)
    windows[3].title = "A much longer title while dragging the incoming tab"
    refresh()
    if presentation == .alwaysVisible { #expect(view.strip.tabFrame(1) != previous) }
    #expect(content.renderedTabFrame(windows[0].id) == view.strip.tabFrame(1))
}

