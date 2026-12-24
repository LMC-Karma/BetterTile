import AppKit
import BetterTileCore
import Testing
@testable import BetterTileMacOS

@MainActor private final class AutoHideClock {
    var now = 0.0
}

@MainActor private final class AutoHidePanelLog {
    var panels: [AutoHideCountingPanel] = []
}

/// Counts writes to `ignoresMouseEvents`.
private final class AutoHideCountingPanel: NSPanel {
    var inputWrites = 0
    override var ignoresMouseEvents: Bool {
        get { super.ignoresMouseEvents }
        set { inputWrites += 1; super.ignoresMouseEvents = newValue }
    }
}

/// Gives every empty pane two tabs.
private func fillingEmptyPanes(_ state: TabbedLayoutState) -> TabbedLayoutState {
    var state = state
    for pane in state.panes where pane.tabs.isEmpty {
        for index in 0..<2 {
            let id = WindowID(rawValue: "\(pane.id)-\(index)")
            state.reconcile(windowIDs: state.windowIDs.sorted { $0.rawValue < $1.rawValue } + [id], removed: [], focused: nil)
            state.move(id, to: pane.id)
        }
    }
    return state
}

@MainActor private final class AutoHideFixture {
    let clock = AutoHideClock()
    let overlay: TabbedOverlayController
    let state: TabbedLayoutState
    let bounds: BTRect
    var views: [TabbedPaneView] = []
    let panelLog = AutoHidePanelLog()

    init(width: Double = 800, height: Double = 720, preset: TabbedPreset = .single, state: TabbedLayoutState? = nil, reduceMotion: Bool = true, pointerTicks: ResizeDisplayLink = ResizeDisplayLink(automatic: false)) {
        _ = NSApplication.shared
        bounds = BTRect(x: 40000, y: 0, width: width, height: height)
        let state = fillingEmptyPanes(state ?? TabbedLayoutState(preset: preset, presentation: .autoHide))
        self.state = state
        let clock = self.clock
        let panelLog = self.panelLog
        overlay = TabbedOverlayController(pointerTicks: pointerTicks, panelFactory: {
            let panel = AutoHideCountingPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panelLog.panels.append(panel)
            return panel
        }, addGlobalKeyMonitor: { _ in NSObject() }, addLocalKeyMonitor: { _ in NSObject() }, removeMonitor: { _ in },
        visibilityClock: { clock.now }, automaticallyAdvanceVisibility: false)
        overlay.refresh(state: state, bounds: bounds, windows: [])
        views = panelLog.panels.compactMap { $0.contentView as? TabbedPaneView }
        views.forEach {
            $0.reduceMotion = { reduceMotion }
            $0.displayOptions = { (false, false) }
            $0.refreshAppearance()
        }
    }

    func tick(to time: Double) {
        clock.now = time
        overlay.advanceBarVisibility()
    }

    /// Includes panels made after the first refresh.
    func view(for paneID: UUID) -> TabbedPaneView? {
        panelLog.panels.lazy.compactMap { $0.contentView as? TabbedPaneView }.first { $0.pane.id == paneID }
    }
}

/// Records ordering without showing a window or taking focus on the shared desktop.
@MainActor private final class AutoHideOrderingPanel: NSPanel {
    var shown = false
    var frontOrders = 0
    var keyRequests = 0
    override var isVisible: Bool { shown }
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) { shown = place != .out }
    override func orderFrontRegardless() { frontOrders += 1; shown = true }
    override func orderOut(_ sender: Any?) { shown = false }
    override func makeKey() { keyRequests += 1 }
}

@MainActor private final class AutoHideOrderingFixture {
    struct Order {
        let panel: NSPanel
        let mode: NSWindow.OrderingMode
        let anchor: Int
        let wasCollapsed: Bool
    }

    var now = 0.0
    var panels: [AutoHideOrderingPanel] = []
    var orders: [Order] = []
    let state = fillingEmptyPanes(TabbedLayoutState(preset: .single, presentation: .autoHide))
    let bounds = BTRect(x: 40000, y: 0, width: 800, height: 720)
    var paneID: UUID { state.activePaneID }
    var strip: AutoHideOrderingPanel { panels.first { $0.contentView is TabbedPaneView }! }
    var view: TabbedPaneView { strip.contentView as! TabbedPaneView }
    lazy var overlay = TabbedOverlayController(panelFactory: { [unowned self] in
        let panel = AutoHideOrderingPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                          backing: .buffered, defer: false)
        panels.append(panel)
        return panel
    }, addGlobalKeyMonitor: { _ in NSObject() }, addLocalKeyMonitor: { _ in NSObject() }, removeMonitor: { _ in },
    orderPanel: { [unowned self] panel, mode, anchor in
        orders.append(Order(panel: panel, mode: mode, anchor: anchor,
                            wasCollapsed: (panel.contentView as? TabbedPaneView)?.collapsed == true))
        panel.order(mode, relativeTo: anchor)
    }, visibilityClock: { [unowned self] in now }, automaticallyAdvanceVisibility: false)

    init(anchor: Int? = 101, reduceMotion: Bool = true) {
        _ = NSApplication.shared
        refresh(anchor: anchor)
        view.reduceMotion = { reduceMotion }
        orders.removeAll()
    }

    func refresh(anchor: Int?, obscuringFrames: [BTRect] = []) {
        let numbers = anchor.map { [state.activeWindowID!: $0] } ?? [:]
        overlay.refresh(state: state, bounds: bounds, windows: [], obscuringFrames: obscuringFrames,
                        selectedWindowNumbers: numbers)
    }

    func tick(to time: Double) {
        now = time
        overlay.advanceBarVisibility()
    }

    func hover() { overlay.updateAutoHidePointer(at: BTPoint(x: bounds.minX + 100, y: 3)) }
    func leave() { overlay.updateAutoHidePointer(at: BTPoint(x: bounds.minX + 100, y: 100)) }
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func autoHideRevealHoverOrdersAboveAnchorExactlyOnceBeforeExpansion(reduceMotion: Bool) throws {
    let f = AutoHideOrderingFixture(reduceMotion: reduceMotion)
    defer { f.overlay.hide() }
    #expect(f.strip.level == .normal && f.strip.isVisible && f.view.collapsed)
    f.hover()
    f.tick(to: 0.079)
    #expect(f.orders.isEmpty)
    f.tick(to: 0.081)
    #expect(!f.view.collapsed)
    #expect(f.orders.count == 1, "Revealing a visible anchored strip must order it above its window exactly once")
    let order = try #require(f.orders.first)
    #expect(order.panel === f.strip && order.mode == .above && order.anchor == 101)
    #expect(order.wasCollapsed, "Order the strip before its expand animation starts")
    f.hover()
    f.tick(to: 0.250)
    #expect(f.orders.count == 1, "A revealed strip must not be ordered again on pointer samples or animation ticks")
    #expect(f.strip.keyRequests == 0 && f.strip.frontOrders == 0)
}

@Test(.macOSTestApplication) @MainActor
func autoHideRevealWhileSpaceSuspendedOrdersNothing() {
    let f = AutoHideOrderingFixture()
    defer { f.overlay.hide() }
    f.hover()
    f.overlay.prepareForSpaceChange()
    f.hover()
    f.tick(to: 1)
    f.overlay.holdApplicationPicker(f.paneID, enabled: true)
    #expect(!f.overlay.showTabBar())
    #expect(f.view.collapsed)
    #expect(f.orders.isEmpty, "A Space-suspended overlay must not order a panel for reveal or collapse")
    #expect(f.strip.keyRequests == 0)
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func autoHideRevealUsesRefreshedAnchorAndDiscardsRemovedSelection(removesSelected: Bool) throws {
    let f = AutoHideOrderingFixture()
    defer { f.overlay.hide() }
    if removesSelected {
        f.overlay.removeUnavailableWindows([try #require(f.state.activeWindowID)])
        #expect(!f.view.pane.tabs.isEmpty)
    } else { f.refresh(anchor: 202) }
    f.orders.removeAll()
    f.hover()
    f.tick(to: 0.081)
    #expect(!f.view.collapsed)
    if removesSelected {
        #expect(f.orders.isEmpty, "A removed selected tab must not leave an anchor for reveal")
    } else {
        #expect(f.orders.count == 1, "Reveal must use the latest validated anchor")
        #expect(f.orders.first?.anchor == 202)
    }
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func autoHideLastTabClosureRestoresEmptyPaneInputWithPointerObservation(retainedLifecycle: Bool) throws {
    _ = NSApplication.shared
    var pointer = BTPoint(x: 40700, y: 100)
    var panels: [NSPanel] = []
    let overlay = TabbedOverlayController(panelFactory: {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panels.append(panel)
        return panel
    }, addGlobalKeyMonitor: { _ in NSObject() }, addLocalKeyMonitor: { _ in NSObject() }, removeMonitor: { _ in },
    observesAutoHidePointer: true, automaticallyAdvanceVisibility: false, pointerLocation: { pointer })
    defer { overlay.hide() }
    var state = TabbedLayoutState(preset: .columns, presentation: .autoHide)
    let id = WindowID(rawValue: "last-tab-input")
    state.reconcile(windowIDs: [id], removed: [], focused: id)
    let paneID = try #require(state.panes.first { $0.tabs.contains(id) }?.id)
    let bounds = BTRect(x: 40000, y: 0, width: 800, height: 700)
    overlay.refresh(state: state, bounds: bounds, windows: [])
    let panel = try #require(panels.first { ($0.contentView as? TabbedPaneView)?.pane.id == paneID })
    #expect(panel.ignoresMouseEvents)
    state.removeClosedWindow(id)
    if retainedLifecycle { overlay.removeUnavailableWindows([id]) }
    else { overlay.refresh(state: state, bounds: bounds, windows: []) }
    #expect(!panel.ignoresMouseEvents)
    pointer = BTPoint(x: 40100, y: 100)
    overlay.updateAutoHidePointer(at: pointer)
    #expect(!panel.ignoresMouseEvents)
    let view = try #require(panel.contentView as? TabbedPaneView)
    view.layoutSubtreeIfNeeded()
    for button in [view.content.emptyAddButton, view.content.galleryButton] {
        #expect(!button.isHiddenOrHasHiddenAncestor)
        #expect(button.isEnabled)
        #expect(button.window === panel)
    }
}

@Test(.macOSTestApplication) @MainActor func autoHidePointerDwellReentryAndPriorityUseInjectedClock() throws {
    let fixture = AutoHideFixture()
    defer { fixture.overlay.hide() }
    let view = try #require(fixture.views.first)
    let inside = BTPoint(x: fixture.bounds.minX + 100, y: 3)
    let outside = BTPoint(x: fixture.bounds.minX + 100, y: 100)
    fixture.overlay.updateAutoHidePointer(at: inside)
    fixture.tick(to: 0.079)
    #expect(view.collapsed)
    fixture.overlay.updateAutoHidePointer(at: outside)
    fixture.tick(to: 1)
    #expect(view.collapsed)
    fixture.overlay.updateAutoHidePointer(at: inside)
    fixture.tick(to: 1.081)
    #expect(!view.collapsed)
    fixture.overlay.updateAutoHidePointer(at: outside)
    fixture.tick(to: 1.380)
    #expect(!view.collapsed)
    fixture.overlay.updateAutoHidePointer(at: inside)
    fixture.tick(to: 2)
    #expect(!view.collapsed)
    fixture.overlay.updateAutoHidePointer(at: outside)
    fixture.tick(to: 2.301)
    #expect(view.collapsed)
    fixture.overlay.updateAutoHidePointer(at: BTPoint(x: fixture.bounds.minX + 2, y: 8))
    fixture.tick(to: 3)
    #expect(view.collapsed)
    #expect(view.window?.ignoresMouseEvents == true)
    fixture.overlay.updateAutoHidePointer(at: inside)
    #expect(view.window?.ignoresMouseEvents == false)
    fixture.overlay.dividerIsDragging = { true }
    fixture.tick(to: 4)
    #expect(view.collapsed)
    fixture.overlay.updateAutoHidePointer(at: inside)
    #expect(view.window?.ignoresMouseEvents == true)
    fixture.overlay.hide()
    fixture.tick(to: 5)
    #expect(view.window?.isVisible == false)
}

@Test(.macOSTestApplication) @MainActor func autoHideCollapseSurvivesRefreshAndStopsForReducedMotionOrSpaceChange() throws {
    let fixture = AutoHideFixture(reduceMotion: false)
    defer { fixture.overlay.hide() }
    let view = try #require(fixture.views.first)
    fixture.overlay.updateAutoHidePointer(at: BTPoint(x: fixture.bounds.minX + 100, y: 3))
    fixture.tick(to: 0.080)
    fixture.tick(to: 0.250)
    fixture.overlay.updateAutoHidePointer(at: BTPoint(x: fixture.bounds.minX + 100, y: 100))
    fixture.tick(to: 0.550)
    fixture.tick(to: 0.640)
    let before = view.autoHidePresentation(at: fixture.clock.now)
    fixture.overlay.refresh(state: fixture.state, bounds: fixture.bounds, windows: [])
    #expect(view.isAutoHideCollapsing(at: fixture.clock.now))
    #expect(view.autoHidePresentation(at: fixture.clock.now).height == before.height)
    view.reduceMotion = { true }
    fixture.tick(to: 0.641)
    #expect(view.autoHideAnimationDeadline == nil)
    #expect(view.content.isHidden)
    #expect(view.window?.frame.height == 6)
    view.reduceMotion = { false }
    fixture.overlay.updateAutoHidePointer(at: BTPoint(x: fixture.bounds.minX + 100, y: 3))
    fixture.tick(to: 0.722)
    #expect(view.autoHideAnimationDeadline != nil)
    fixture.overlay.prepareForSpaceChange()
    #expect(view.autoHideAnimationDeadline == nil)
    #expect(view.content.isHidden)
    #expect(view.window?.frame.height == 6)
}

@Test(.macOSTestApplication) @MainActor func autoHideReducedMotionCollapseIsInstant() throws {
    let fixture = AutoHideFixture(reduceMotion: true)
    defer { fixture.overlay.hide() }
    let view = try #require(fixture.views.first)
    fixture.overlay.updateAutoHidePointer(at: BTPoint(x: fixture.bounds.minX + 100, y: 3))
    fixture.tick(to: 0.080)
    fixture.overlay.updateAutoHidePointer(at: BTPoint(x: fixture.bounds.minX + 100, y: 100))
    fixture.tick(to: 0.381)
    #expect(view.collapsed && view.content.isHidden)
    #expect(view.layer?.mask == nil)
    #expect(view.content.layer?.animation(forKey: "autoHideFade") == nil)
    #expect(view.autoHideAnimationDeadline == nil)
    #expect(view.window?.frame.height == 6)
}

@Suite(.macOSTestApplication, .serialized) @MainActor struct TabbedAutoHideSnapshots {
}

/// The uncached rule, from the current frames: the pane whose collapsed band takes a sample.
private func referenceBandPane(at point: BTPoint, state: TabbedLayoutState, bounds: BTRect) -> UUID? {
    guard state.presentation == .autoHide else { return nil }
    let frames = state.frames(in: bounds)
    return state.panes.first { pane in
        guard !pane.tabs.isEmpty, let frame = frames[pane.id] else { return false }
        return BTRect(x: frame.minX, y: frame.minY, width: frame.size.width, height: 6).contains(point)
            && point.x >= frame.minX + 7 && point.x < frame.maxX - 7
    }?.id
}

/// The uncached rule, from the current frames: the panes whose side lanes leave a sample to resize handles.
private func referenceLanePanes(at point: BTPoint, state: TabbedLayoutState, bounds: BTRect) -> Set<UUID> {
    guard state.presentation == .autoHide else { return [] }
    let frames = state.frames(in: bounds)
    return Set(state.panes.filter { pane in
        guard !pane.tabs.isEmpty, let frame = frames[pane.id] else { return false }
        return point.x < frame.minX + 7 || point.x >= frame.maxX - 7
    }.map(\.id))
}

/// The uncached rule, from the current frames: the pane whose full strip contains a sample.
private func referenceInputPane(at point: BTPoint, state: TabbedLayoutState, bounds: BTRect) -> UUID? {
    guard state.presentation == .autoHide else { return nil }
    let frames = state.frames(in: bounds)
    return state.panes.first { pane in
        guard !pane.tabs.isEmpty, let frame = frames[pane.id] else { return false }
        return BTRect(x: frame.minX, y: frame.minY, width: frame.size.width, height: state.presentation.barHeight).contains(point)
    }?.id
}

/// After each kind of layout change, samples use the new frames and bands, never the cached ones.
@Test(.macOSTestApplication, arguments: ["refresh relayout", "resize relayout", "closed tabs", "display", "gap",
                  "Always visible", "Auto-hide on", "space change", "mode exit"])
@MainActor func autoHidePointerNeverUsesGeometryFromBeforeAChange(_ change: String) throws {
    let initial = fillingEmptyPanes(TabbedLayoutState(preset: .columns, presentation: change == "Auto-hide on" ? .alwaysVisible : .autoHide))
    let fixture = AutoHideFixture(width: 1200, state: initial)
    defer { fixture.overlay.hide() }
    let overlay = fixture.overlay
    let old = (state: fixture.state, bounds: fixture.bounds)
    // Fill the cache with the first layout, away from every band.
    for x in stride(from: old.bounds.minX, to: old.bounds.maxX, by: 5) {
        overlay.updateAutoHidePointer(at: BTPoint(x: x, y: old.bounds.minY + 200))
    }
    let builds = overlay.autoHidePointerCacheBuilds
    var state = old.state, bounds = old.bounds
    switch change {
    case "refresh relayout", "resize relayout":
        let divider = try #require(state.dividers(in: bounds).first?.branchID)
        let adjusted = state.adjustDivider(divider, by: 0.2, in: bounds)
        #expect(adjusted)
        if change == "refresh relayout" { overlay.refresh(state: state, bounds: bounds, windows: []) }
        else { overlay.refreshResize(state: state, bounds: bounds) }
    case "closed tabs":
        let closed = Set(state.panes[1].tabs)
        for id in closed { state.removeClosedWindow(id) }
        overlay.removeUnavailableWindows(closed)
    case "display":
        bounds = BTRect(x: bounds.minX + 300, y: bounds.minY + 40, width: bounds.size.width - 200, height: bounds.size.height - 40)
        overlay.refresh(state: state, bounds: bounds, windows: [])
    case "gap":
        var layout = state.layout
        layout.metrics.paneGap = 40
        state.synchronize(with: layout)
        overlay.refresh(state: state, bounds: bounds, windows: [])
    case "Always visible", "Auto-hide on":
        state.setPresentation(change == "Always visible" ? .alwaysVisible : .autoHide)
        overlay.refresh(state: state, bounds: bounds, windows: [])
    case "space change":
        overlay.prepareForSpaceChange()
        overlay.updateAutoHidePointer(at: BTPoint(x: bounds.minX + 100, y: bounds.minY + 3))
        #expect(overlay.autoHidePointerCacheBuilds == builds) // A suspended sample reads nothing.
        // The desktop returns after its display moved.
        bounds = BTRect(x: bounds.minX + 300, y: bounds.minY, width: bounds.size.width, height: bounds.size.height)
        overlay.refresh(state: state, bounds: bounds, windows: [])
    default:
        // Tabbed ends, then starts again with another layout.
        overlay.hide()
        state = fillingEmptyPanes(TabbedLayoutState(preset: .rows, presentation: .autoHide))
        overlay.refresh(state: state, bounds: bounds, windows: [])
    }
    #expect(overlay.state == state)
    let xs = stride(from: min(old.bounds.minX, bounds.minX) - 20, through: max(old.bounds.maxX, bounds.maxX) + 20, by: 1.0)
    let bandRows = Set([old.state.frames(in: old.bounds), state.frames(in: bounds)].flatMap(\.values).map { $0.minY + 3 })

    // A sample that the old and new bands answer differently reveals only what the new band says.
    let distinguishing = bandRows.sorted().lazy.flatMap { y in xs.lazy.map { BTPoint(x: $0, y: y) } }.first {
        referenceBandPane(at: $0, state: old.state, bounds: old.bounds) != referenceBandPane(at: $0, state: state, bounds: bounds)
    }
    let point = try #require(distinguishing, "No sample tells the old geometry from the new one.")
    let expected = referenceBandPane(at: point, state: state, bounds: bounds)
    overlay.updateAutoHidePointer(at: point)
    fixture.tick(to: fixture.clock.now + 0.081)
    if state.presentation == .autoHide {
        for pane in state.panes where !pane.tabs.isEmpty {
            #expect(fixture.view(for: pane.id)?.collapsed == (pane.id != expected), "\(point)")
        }
    }

    // Along the new strips, every pane's side lanes follow the new frames; empty panes and other
    // presentations keep input. Samples outside every strip return early and change no input.
    var mismatches: [String] = []
    var checked = 0
    for y in Set(state.frames(in: bounds).values.map { $0.minY + 3 }).sorted() {
        for x in xs {
            let sample = BTPoint(x: x, y: y)
            let inStrip = referenceInputPane(at: sample, state: state, bounds: bounds) != nil
            guard inStrip || state.presentation != .autoHide else { continue }
            overlay.updateAutoHidePointer(at: sample)
            checked += 1
            let lanes = referenceLanePanes(at: sample, state: state, bounds: bounds)
            for pane in state.panes {
                guard let panel = fixture.view(for: pane.id)?.window else { continue }
                if panel.ignoresMouseEvents != lanes.contains(pane.id) { mismatches.append("pane \(pane.id) at \(sample)") }
            }
        }
    }
    #expect(checked > 100)
    #expect(mismatches.isEmpty, "\(mismatches.prefix(5))")
    #expect(overlay.autoHidePointerCacheBuilds == builds + 1)
}

/// Moves over the windows return before any per-pane work, unless a hover must end. Moves along a
/// strip write `ignoresMouseEvents` only when it changes. The hover timing stays the same.
@Test(.macOSTestApplication) @MainActor func autoHidePointerReturnsEarlyOutsideEveryStrip() throws {
    let fixture = AutoHideFixture(width: 1200, preset: .grid)
    defer { fixture.overlay.hide() }
    let overlay = fixture.overlay
    let frames = fixture.state.frames(in: fixture.bounds)
    let ordered = fixture.state.panes.compactMap { frames[$0.id] }
    let first = try #require(frames[fixture.state.panes[0].id])
    let view = try #require(fixture.view(for: fixture.state.panes[0].id))
    let panels = fixture.panelLog.panels
    func overWindows(_ count: Int) {
        for index in 0..<count {
            let frame = ordered[index % ordered.count]
            overlay.updateAutoHidePointer(at: BTPoint(x: frame.minX + 10 + Double((index * 37) % Int(frame.size.width - 20)),
                                                      y: frame.minY + 40 + Double(index % 200)))
        }
    }
    // The first sample of a geometry is a full pass.
    overWindows(1)
    let passes = overlay.autoHidePointerPasses
    let firstWrites = panels.map(\.inputWrites)
    overWindows(500)
    #expect(overlay.autoHidePointerPasses == passes)
    #expect(panels.map(\.inputWrites) == firstWrites)

    // Inside a band: a full pass, and the same 80 ms dwell.
    overlay.updateAutoHidePointer(at: BTPoint(x: first.minX + 40, y: first.minY + 3))
    #expect(overlay.autoHidePointerPasses == passes + 1)
    fixture.tick(to: 0.079)
    #expect(view.collapsed)
    fixture.tick(to: 0.081)
    #expect(!view.collapsed)
    // Along the revealed strip, away from the side lanes, no panel's input changes.
    let writes = panels.map(\.inputWrites)
    for index in 0..<200 {
        overlay.updateAutoHidePointer(at: BTPoint(x: first.minX + 10 + Double(index % Int(first.size.width - 20)),
                                                  y: first.minY + Double(index % 34)))
    }
    #expect(overlay.autoHidePointerPasses == passes + 201)
    #expect(panels.map(\.inputWrites) == writes)
    #expect(!view.collapsed)

    // Leaving takes one full pass to end the hover; later moves return early. The same 300 ms delay applies.
    overWindows(1)
    #expect(overlay.autoHidePointerPasses == passes + 202)
    overWindows(300)
    #expect(overlay.autoHidePointerPasses == passes + 202)
    fixture.tick(to: 0.081 + 0.299)
    #expect(!view.collapsed)
    fixture.tick(to: 0.081 + 0.301)
    #expect(view.collapsed)
    overWindows(100)
    #expect(overlay.autoHidePointerPasses == passes + 202)
    #expect(overlay.autoHidePointerCacheBuilds == 1)
}

@Test(.macOSTestApplication) @MainActor func autoHideCoalescesBandEntryExitAndFlushesAPress() throws {
    let ticks = ResizeDisplayLink(automatic: false)
    let fixture = AutoHideFixture(pointerTicks: ticks)
    let overlay = fixture.overlay
    defer { overlay.hide() }
    let frame = try #require(fixture.state.frames(in: fixture.bounds)[fixture.state.panes[0].id])
    let view = try #require(fixture.view(for: fixture.state.panes[0].id))
    let band = BTPoint(x: frame.minX + 50, y: frame.minY + 3)
    let body = BTPoint(x: frame.minX + 50, y: frame.minY + 100)
    let passes = overlay.autoHidePointerPasses
    for _ in 0..<1000 { overlay.queueAutoHidePointer(at: band) }
    #expect(overlay.autoHidePointerPasses == passes)
    ticks.fire()
    #expect(overlay.autoHidePointerPasses == passes + 1)
    fixture.tick(to: 0.079)
    #expect(view.collapsed)
    fixture.tick(to: 0.081)
    #expect(!view.collapsed)
    for _ in 0..<1000 { overlay.queueAutoHidePointer(at: band) }
    overlay.queueAutoHidePointer(at: body)
    ticks.fire()
    #expect(overlay.autoHidePointerPasses == passes + 2)
    fixture.tick(to: 0.380)
    #expect(!view.collapsed)
    fixture.tick(to: 0.382)
    #expect(view.collapsed)
    overlay.queueAutoHidePointer(at: band)
    overlay.flushAutoHidePointer()
    #expect(overlay.autoHidePointerPasses == passes + 3)
    ticks.fire()
    #expect(overlay.autoHidePointerPasses == passes + 3)
    overlay.queueAutoHidePointer(at: body)
    overlay.hide()
    ticks.fire()
    #expect(overlay.autoHidePointerPasses == passes + 3)
}
