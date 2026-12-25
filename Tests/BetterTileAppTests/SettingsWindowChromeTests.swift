// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

/// The Settings window's title bar after layout, in the window the app builds. On macOS 26 release
/// 0.7.3 showed the window title over the page header, beside the back and forward capsule, and the
/// owner saw the title-bar band over the page column let windows behind show through. macOS 27 drew
/// neither. The title did not show when the window opened: it showed after the first page change in
/// the sidebar, when SwiftUI scene bridging set the window's `titleVisibility` to `.visible`, and it
/// then stayed. The checks therefore run after page changes too. They read what the window shows, so
/// they fail whatever part of the system causes it. The offscreen checks run everywhere;
/// `NativeFocusSettingsWindowChromeTests` repeats them on a real display.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct SettingsWindowChromeTests {

    /// The title stays hidden after the person changes the page in the sidebar. This is the step that
    /// showed the title in 0.7.3 on macOS 26.
    @Test func changingThePageShowsNoTitle() async throws {
        let window = try await SettingsChromeWindow(selection: .general)
        defer { window.close() }
        for page in SettingsChromeWindow.pageChanges {
            try await window.choose(page)
            window.expectNoTitle(after: page)
        }
        window.expectThePageLayerCoversTheBand()
    }

}

// The first checks opened the window and never changed the page, so they missed the fault offscreen
// and on screen alike (macOS 26.6.2 and 26.7.2, 2026-12-03). With a page change the offscreen checks
// reproduce it too. These tests repeat the checks in a shown window, activated and key, as
// `showSettings()` does. They need a display the test may use and permission to activate the test
// process, so they run only in the native focus lane with window-server checks on
// (`BETTERTILE_LOCAL_WINDOW_TESTS=1`, set by CI), and only with a named display
// (`BT_SETTINGS_CHROME_SCREEN`, a display's localized name) or on CI, which has one display.
@Suite(.enabled(if: NativeFocusTestLane.isEnabled && OffscreenTestWindows.localWindowTestsEnabled
                    && SettingsChromeWindow.onScreenDisplayIsNamed,
                "Set BETTERTILE_NATIVE_FOCUS_TESTS=1, BETTERTILE_LOCAL_WINDOW_TESTS=1 and BT_SETTINGS_CHROME_SCREEN"), .nativeFocus)
@MainActor struct NativeFocusSettingsWindowChromeTests {
    /// With a Dock icon (`.regular`, the owner's setting) and without one (`.accessory`): no title when
    /// the window opens and after each page change in the sidebar, the band covered, and the header clear
    /// of the window buttons, the sidebar and any title text. With
    /// `BT_SETTINGS_CHROME_PNG` set, it then writes the window frame view (`-onscreen-<policy>`) and,
    /// where the test may record the screen, the composited window (`-onscreen-<policy>-screen`).
    @Test(.appTestApplication, .serialized, .settingsUI, arguments: [true, false])
    func theShownWindowShowsNoTitleAndCoversTheBand(dockIcon: Bool) async throws {
        let screen = try #require(SettingsChromeWindow.onScreenDisplay, "No display for the on-screen check")
        let previousPolicy = NSApp.activationPolicy()
        let previousApp = NSWorkspace.shared.frontmostApplication
        NSApp.setActivationPolicy(dockIcon ? .regular : .accessory)
        defer {
            NSApp.setActivationPolicy(previousPolicy == .regular ? .accessory : previousPolicy)
            NSApp.deactivate()
            previousApp?.activate()
        }
        let window = try await SettingsChromeWindow(selection: .general, onScreen: screen)
        defer { window.close() }
        let policy = dockIcon ? "regular" : "accessory"
        print("Settings chrome on screen (\(policy)): macOS \(ProcessInfo.processInfo.operatingSystemVersionString),"
              + " key \(window.window.isKeyWindow), active \(NSApp.isActive), frame \(window.window.frame),"
              + " display \(screen.localizedName)")
        window.expectNoTitle()
        for page in SettingsChromeWindow.pageChanges {
            try await window.choose(page)
            window.expectNoTitle(after: page)
        }
        window.expectThePageLayerCoversTheBand()
        try window.expectTheHeaderClearsTheChrome()
        if let path = ProcessInfo.processInfo.environment["BT_SETTINGS_CHROME_PNG"] {
            let picture = dockIcon ? path : SettingsChromeWindow.path(path, suffix: "-onscreen-\(policy)")
            try window.writePicture(to: picture)
            window.recordScreen(to: SettingsChromeWindow.path(path, suffix: "-onscreen-\(policy)-screen"))
        }
    }
}

/// The Settings window as `showSettings()` builds it, after layout: offscreen by default, or shown
/// on a display, activated and key.
@MainActor struct SettingsChromeWindow {
    static let title = "BetterTile Settings"
    static let frameAutosaveName = "BetterTileSettingsWindowChromeTest"

    let model: BetterTileModel
    let host: NSHostingController<AnyView>
    let window: NSWindow
    let content: NSView

    /// - Parameter reduceTransparency: Forces the setting; nil keeps the machine's own. Off by default,
    ///   so the page layer is an AppKit view the checks can find on every runner.
    /// - Parameter onScreen: Shows the window on this display, as the app does, instead of offscreen.
    init(selection: SettingsDestination, size: NSSize = NSSize(width: 1060, height: 704),
         reduceTransparency: Bool? = false, onScreen screen: NSScreen? = nil) async throws {
        model = makeModel(system: FakeAppWindowSystem())
        var root = AnyView(SettingsTestFactory.makeSettingsView(model: model, openSetup: {}, selection: selection)
            // SwiftUI builds its accessibility tree only while accessibility is in use.
            .environment(\.accessibilityEnabled, true))
        if let reduceTransparency {
            root = AnyView(root.environment(\._accessibilityReduceTransparency, reduceTransparency))
        }
        host = NSHostingController(rootView: root)
        UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(Self.frameAutosaveName)")
        if let screen {
            window = SettingsWindowChrome.makeSettingsWindow(host: host, title: Self.title,
                                                             frameAutosaveName: Self.frameAutosaveName)
            SettingsWindowChrome.present(window, created: true) { window in
                // The app centres the window on the main display; the test centres it on its own display.
                let area = screen.visibleFrame
                window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2,
                                              y: area.midY - window.frame.height / 2))
            }
        } else {
            window = SettingsWindowChrome.makeSettingsWindow(host: host, title: Self.title,
                                                             frameAutosaveName: Self.frameAutosaveName) {
                OffscreenTestWindow(contentRect: $0, styleMask: $1, backing: .buffered, defer: true)
            }
            window.setContentSize(size)
            window.orderFrontRegardless()
        }
        content = try #require(window.contentView)
        let subtitle = selection == .savedLayouts ? nil : selection.subtitle
        let content = content
        try await waitForSettingsUI("the \(selection.rawValue) page and the split view", in: content, timeout: .seconds(10)) {
            Self.splitView(in: content)?.arrangedSubviews.count ?? 0 >= 2
                && subtitle.map { text in AXProbe.all(under: content).contains { AXProbe.label($0).contains(text) } } ?? true
        }
        if screen != nil {
            // Give AppKit time to make the window key and to draw a few frames. A hosted runner may not
            // make it key; the checks still read the shown window.
            let window = window
            _ = await settleSettingsUI(in: content, timeout: .seconds(3)) { window.isKeyWindow && window.isVisible }
            turnNativeRunLoop(40, layout: content, display: true)
        } else {
            turnNativeRunLoop(10, layout: content)
        }
    }

    func close() {
        window.orderOut(nil)
        window.close()
        model.shutdown()
        UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(Self.frameAutosaveName)")
    }

    // MARK: Pages

    /// Page changes that end on General, so the header check that follows reads the General header.
    static let pageChanges: [SettingsDestination] = [.savedLayouts, .layoutWheel, .general]

    /// Chooses `page` in the sidebar as a click does: the outline view behind the SwiftUI list selects
    /// the row, and the list writes the choice to the Settings navigator.
    func choose(_ page: SettingsDestination) async throws {
        let outline = try #require(Self.views(NSOutlineView.self, in: content, skipping: nil).first,
                                   "No sidebar outline view")
        let row = try #require((0 ..< outline.numberOfRows).first { row in
            // The row's text is the accessibility value of its static text, not a label.
            outline.view(atColumn: 0, row: row, makeIfNecessary: true).map { cell in
                AXProbe.all(under: cell).contains {
                    AXProbe.string($0, #selector(NSAccessibilityProtocol.accessibilityValue)) == page.rawValue
                }
            } ?? false
        }, "No sidebar row for \(page.rawValue)")
        outline.selectRowIndexes([row], byExtendingSelection: false)
        let content = content
        let subtitle = page == .savedLayouts ? nil : page.subtitle
        try await waitForSettingsUI("the \(page.rawValue) page", in: content, timeout: .seconds(10)) {
            outline.selectedRow == row
                && subtitle.map { text in AXProbe.all(under: content).contains { AXProbe.label($0).contains(text) } } ?? true
        }
        // SwiftUI updates the window title bar after the page's own update.
        turnNativeRunLoop(10, layout: content, display: true)
    }

    // MARK: Checks

    /// No toolbar, no visible title text in the title bar or the page, the title kept for the Window
    /// menu. The bridging option is the fix's own setting, a secondary check only.
    func expectNoTitle(after page: SettingsDestination? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
        let step = page.map { " after choosing \($0.rawValue)" } ?? ""
        let shown = visibleTitleFields
        #expect(shown.isEmpty, "The title bar shows the title\(step) at \(shown.map { $0.convert($0.bounds, to: nil) })",
                sourceLocation: sourceLocation)
        #expect(window.toolbar.map { !$0.isVisible } ?? true, "The window shows a toolbar\(step)", sourceLocation: sourceLocation)
        #expect(window.titleVisibility == .hidden, "The window title is visible\(step)", sourceLocation: sourceLocation)
        #expect(window.titlebarAppearsTransparent, sourceLocation: sourceLocation)
        #expect(window.title == Self.title, sourceLocation: sourceLocation)
        #expect(!AXProbe.all(under: content).contains { AXProbe.label($0) == Self.title },
                "The page shows the window title", sourceLocation: sourceLocation)
        #expect(host.sceneBridgingOptions == [], sourceLocation: sourceLocation)
    }

    func expectThePageLayerCoversTheBand(sourceLocation: SourceLocation = #_sourceLocation) {
        let band = titleBarBandOverThePageColumn
        #expect(band.height >= 28, "Title bar band \(band)", sourceLocation: sourceLocation)
        let layers = pageLayers
        #expect(layers.contains { $0.convert($0.bounds, to: nil).insetBy(dx: -0.5, dy: -0.5).contains(band) },
                "No page layer covers the band \(band): \(layers.map { $0.convert($0.bounds, to: nil) })",
                sourceLocation: sourceLocation)
    }

    /// The header and Back start right of the sidebar column, stay below the window top, and overlap no
    /// window button and no title text; Back stays in the band.
    func expectTheHeaderClearsTheChrome(sourceLocation: SourceLocation = #_sourceLocation) throws {
        let header = try #require(screenFrame(containing: SettingsDestination.general.subtitle), sourceLocation: sourceLocation)
        let back = try #require(screenFrame(labelled: "Back"), sourceLocation: sourceLocation)
        let sidebarRight = try #require(sidebarScreenFrame, sourceLocation: sourceLocation).maxX
        let top = window.frame.maxY
        let titles = visibleTitleFields.map { window.convertToScreen($0.convert($0.bounds, to: nil)) }
        for (name, frame) in [("Header", header), ("Back", back)] {
            #expect(frame.minX >= sidebarRight - 0.5, "\(name) \(frame) starts left of the sidebar edge \(sidebarRight)",
                    sourceLocation: sourceLocation)
            #expect(frame.maxY <= top + 0.5, "\(name) \(frame) reaches above the window top \(top)", sourceLocation: sourceLocation)
            for button in windowButtonScreenFrames + titles {
                #expect(!frame.intersects(button), "\(name) \(frame) overlaps the title bar item at \(button)",
                        sourceLocation: sourceLocation)
            }
        }
        #expect(top - back.maxY < titleBarHeight, "The capsule left the title-bar band", sourceLocation: sourceLocation)
    }

    // MARK: Pictures

    /// The window frame view, title bar included, drawn by AppKit into a bitmap.
    func writePicture(to path: String) throws {
        let frame = try #require(content.superview)
        let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path))
    }

    /// The window as the window server composites it, with `screencapture`. Needs screen recording
    /// permission; without it the file is missing or blank, and the test only notes that.
    func recordScreen(to path: String) {
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l", String(window.windowNumber), path]
        do {
            try capture.run()
            capture.waitUntilExit()
            print("screencapture exit \(capture.terminationStatus): \(path)")
        } catch {
            print("screencapture failed: \(error)")
        }
    }

    static func path(_ path: String, suffix: String) -> String {
        let url = URL(fileURLWithPath: path)
        let name = url.deletingPathExtension().lastPathComponent + suffix
        return url.deletingLastPathComponent().appending(path: name).appendingPathExtension("png").path
    }

    // MARK: Displays

    /// The display named in `BT_SETTINGS_CHROME_SCREEN`, or on CI the main display. Never any other
    /// display: on a developer Mac the other displays belong to the user.
    static var onScreenDisplay: NSScreen? {
        let environment = ProcessInfo.processInfo.environment
        if let name = environment["BT_SETTINGS_CHROME_SCREEN"] {
            return NSScreen.screens.first { $0.localizedName == name }
        }
        return environment["CI"] != nil ? NSScreen.main : nil
    }

    nonisolated static var onScreenDisplayIsNamed: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["BT_SETTINGS_CHROME_SCREEN"] != nil || environment["CI"] != nil
    }

    // MARK: Geometry

    /// The height of the title bar over the full-size content.
    var titleBarHeight: CGFloat { window.frame.height - window.contentLayoutRect.height }

    /// The title bar's strip right of the sidebar column, in window coordinates.
    var titleBarBandOverThePageColumn: NSRect {
        let sidebarRight = sidebarFrame?.maxX ?? 0
        return NSRect(x: sidebarRight, y: window.frame.height - titleBarHeight,
                      width: window.frame.width - sidebarRight, height: titleBarHeight)
    }

    /// AppKit text fields in the window frame, outside the page, that show the window title.
    var visibleTitleFields: [NSTextField] {
        guard let frame = content.superview else { return [] }
        return Self.views(NSTextField.self, in: frame, skipping: content).filter { field in
            field.stringValue == window.title && !field.isHiddenOrHasHiddenAncestor && field.alphaValue > 0.01
                && !field.bounds.isEmpty
        }
    }

    /// The behind-window blur of the page layer.
    var pageLayers: [NSVisualEffectView] {
        Self.views(NSVisualEffectView.self, in: content, skipping: nil).filter {
            $0.blendingMode == .behindWindow && $0.material == .windowBackground && !$0.isHiddenOrHasHiddenAncestor
        }
    }

    var sidebarFrame: NSRect? {
        guard let sidebar = Self.splitView(in: content)?.arrangedSubviews.first else { return nil }
        return sidebar.convert(sidebar.bounds, to: nil)
    }

    var sidebarScreenFrame: NSRect? { sidebarFrame.map { window.convertToScreen($0) } }

    var windowButtonScreenFrames: [NSRect] {
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { type in
            window.standardWindowButton(type).map { window.convertToScreen($0.convert($0.bounds, to: nil)) }
        }
    }

    /// Accessibility frames are in screen points, with y growing upward.
    func screenFrame(labelled label: String) -> NSRect? {
        AXProbe.all(under: content).first { AXProbe.label($0) == label }.map(AXProbe.frame)
    }

    func screenFrame(containing text: String) -> NSRect? {
        AXProbe.all(under: content).first { AXProbe.label($0).contains(text) }.map(AXProbe.frame)
    }

    static func splitView(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView { return split }
        return view.subviews.lazy.compactMap { splitView(in: $0) }.first
    }

    private static func views<T: NSView>(_ type: T.Type, in view: NSView, skipping skipped: NSView?) -> [T] {
        guard view !== skipped else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0, skipping: skipped) }
    }
}

@MainActor @Suite(.appTestApplication) struct SettingsForegroundTests {
    @MainActor private final class Window {
        let screen = DisplayID(rawValue: "external")
        let desktop = NativeSpaceID(rawValue: 8)
        let foreground = SettingsForeground()
        var current: SettingsForeground.Snapshot?
        var repairs: [BTRect] = []
        let frame = BTRect(x: -900, y: 200, width: 600, height: 450)

        init() {
            current = .init(number: 41, display: screen, space: desktop, frame: frame)
            foreground.read = { [weak self] in self?.current }
            foreground.repair = { [weak self] in self?.repairs.append($0) }
            foreground.selected()
        }

        func place(_ frame: BTRect? = nil) {
            foreground.willPlace([Placement(windowID: WindowID(rawValue: "fixture"), frame: frame ?? self.frame)])
        }

        func leave() {
            foreground.changingSpace()
            current?.isOnActiveSpace = false
            current?.isKey = false
            current?.space = .init(rawValue: 9)
            foreground.settled()
        }

        func returnToSettings() {
            foreground.changingSpace()
            current?.space = desktop
            current?.isOnActiveSpace = true
            foreground.settled()
        }

        func drain() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    @Test func aSheetOrPopoverKeepsItsOwnOrder() async {
        let w = Window()
        w.current?.isKey = false
        w.current?.canOrder = false
        w.place()
        await w.drain()
        #expect(w.foreground.protectsSettings)
        #expect(w.repairs.isEmpty)
        w.current?.canOrder = true
        w.current?.isKey = true
        w.place()
        w.place()
        #expect(await waitFor { w.repairs.count == 1 })
        w.place(w.frame.offsetBy(dx: 1600, dy: 0))
        await w.drain()
        #expect(w.repairs == [w.frame])
    }

    @Test(arguments: ["return", "click", "activation", "close", "instance", "display", "space", "teardown"])
    func aReturnCanRepairOnlyTheChosenInstance(_ change: String) async {
        let w = Window()
        w.place()
        w.leave()
        w.foreground.clickedOutside()
        w.foreground.otherAppActivated()
        #expect(!w.foreground.protectsSettings)
        w.place()
        await w.drain()
        #expect(w.repairs.isEmpty)
        w.returnToSettings()
        switch change {
        case "click": w.foreground.clickedOutside()
        case "activation": w.foreground.otherAppActivated()
        case "close": w.current = nil
        case "instance": w.current?.number = 42
        case "display": w.current?.display = .init(rawValue: "main")
        case "space": w.current?.space = .init(rawValue: 10)
        case "teardown": w.foreground.clear()
        default: break
        }
        await w.drain()
        #expect(w.foreground.protectsSettings == (change == "return"))
        #expect(w.repairs == (change == "return" ? [w.frame] : []))
    }

    @Test(arguments: ["before", "during", "late", "departure", "selected again"])
    func anotherAppCanOwnTheReturnToTheSettingsDesktop(_ timing: String) async {
        let w = Window()
        w.foreground.changingSpace()
        if timing == "departure" { w.foreground.otherAppActivated() }
        w.current?.isOnActiveSpace = false
        w.current?.isKey = false
        w.current?.space = .init(rawValue: 9)
        w.foreground.settled()
        if timing == "before" {
            w.current?.isOnActiveSpace = true
            w.current?.space = w.desktop
            w.foreground.otherAppActivated()
        }
        w.foreground.changingSpace()
        if timing == "during" || timing == "selected again" {
            w.foreground.otherAppActivated()
            // The workspace notification and the stabilization task can
            // both report the start of the same transition.
            w.foreground.changingSpace()
        }
        w.current?.isOnActiveSpace = true
        w.current?.space = w.desktop
        if timing == "late" { w.foreground.otherAppActivated() }
        if timing == "selected again" {
            w.current?.isKey = true
            w.foreground.selected()
        }
        w.foreground.settled()
        await w.drain()
        #expect(w.foreground.protectsSettings == (timing == "departure" || timing == "selected again"))
        #expect(w.repairs == (timing == "departure" ? [w.frame] : []))
    }

    @Test func unknownSpaceNeverPromotesAnInactiveWindow() async {
        let w = Window()
        w.current?.space = nil
        w.foreground.selected()
        w.leave()
        w.foreground.changingSpace()
        w.current?.isOnActiveSpace = true
        w.current?.space = nil
        w.foreground.settled()
        await w.drain()
        #expect(w.repairs.isEmpty)
        #expect(!w.foreground.protectsSettings)
    }

    @Test(arguments: LayoutMode.availableModes)
    func desktopSettlementPreservesSettingsWithoutRefocusingThePreviousApp(_ mode: LayoutMode) async throws {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let display = system.mainDisplay
        let here = NativeSpaceID(rawValue: 3), other = NativeSpaceID(rawValue: 4)
        let target = system.windows[0]
        system.desktopObservation = .init(currentSpaceByDisplay: [display.id: here],
            knownSpacesByDisplay: [display.id: [here, other]], windowMembership: [target.id: [here]])
        system.desktopObservation?.desktopOrder[display.id] = [here, other]
        let model = makeModel(system: system)
        defer { model.shutdown() }
        model.configuration.defaultLayoutMode = mode
        model.ownWindowFrames = { [display.visibleFrame] }
        let w = Window()
        w.current = .init(number: 50, display: display.id, space: here, frame: display.visibleFrame)
        model.settingsForeground.read = { w.current }
        model.settingsForeground.repair = { w.repairs.append($0) }
        model.settingsForeground.selected()
        for space in [other, here] {
            w.current?.isKey = false
            w.current?.isOnActiveSpace = space == here
            w.current?.space = space
            system.desktopObservation?.currentSpaceByDisplay[display.id] = space
            model.beginActiveSpaceStabilization()
            try #require(await system.waitFor { !model.isStabilizingSpace })
            #expect(model.settingsForeground.protectsSettings == (space == here))
        }
        try #require(await waitFor { !w.repairs.isEmpty })
        #expect(system.focusRequests.isEmpty)
        #expect(system.applicationActivations.isEmpty)
        model.settingsForeground.clickedOutside()
        #expect(!model.settingsForeground.protectsSettings)
    }
}

extension SettingsForegroundTests {

}
