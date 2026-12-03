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
/// neither. These checks read the outcome, so they fail whatever part of the system causes it.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct SettingsWindowChromeTests {
    /// SwiftUI adds no toolbar and AppKit draws no title text, on the shell's own pages and on Saved
    /// Layouts, which draws its own header.
    @Test(arguments: [SettingsDestination.general, .savedLayouts])
    func theWindowShowsNoTitle(page: SettingsDestination) async throws {
        let window = try await SettingsChromeWindow(selection: page)
        defer { window.close() }
        #expect(window.host.sceneBridgingOptions == [])
        #expect(window.window.toolbar == nil)
        #expect(window.window.titleVisibility == .hidden)
        #expect(window.window.titlebarAppearsTransparent)
        // The title stays for the Window menu and Mission Control.
        #expect(window.window.title == SettingsChromeWindow.title)
        let shown = window.visibleTitleFields
        #expect(shown.isEmpty, "The title bar shows the title at \(shown.map { $0.convert($0.bounds, to: nil) })")
        #expect(!AXProbe.all(under: window.content).contains { AXProbe.label($0) == SettingsChromeWindow.title },
                "The page shows the window title")
    }

    /// The page layer runs up to the window top over the whole page column, so the band beside the
    /// window buttons is as dense as the rest of the page.
    @Test(arguments: [SettingsDestination.general, .savedLayouts])
    func thePageLayerCoversTheTitleBarBand(page: SettingsDestination) async throws {
        let window = try await SettingsChromeWindow(selection: page)
        defer { window.close() }
        let band = window.titleBarBandOverThePageColumn
        #expect(band.height >= 28, "Title bar band \(band)")
        let layers = window.pageLayers
        #expect(!layers.isEmpty, "No page layer")
        #expect(layers.contains { $0.convert($0.bounds, to: nil).insetBy(dx: -0.5, dy: -0.5).contains(band) },
                "No page layer covers the band \(band): \(layers.map { $0.convert($0.bounds, to: nil) })")
    }

    /// The page header and the back and forward capsule sit in the band, right of the sidebar column
    /// and clear of the window buttons, at both window sizes.
    @Test(arguments: [NSSize(width: 1060, height: 704), NSSize(width: 980, height: 692)])
    func thePageHeaderClearsTheWindowButtonsAndTheSidebar(size: NSSize) async throws {
        let window = try await SettingsChromeWindow(selection: .general, size: size)
        defer { window.close() }
        let header = try #require(window.screenFrame(containing: SettingsDestination.general.subtitle))
        let back = try #require(window.screenFrame(labelled: "Back"))
        let sidebarRight = try #require(window.sidebarScreenFrame).maxX
        let top = window.window.frame.maxY
        for (name, frame) in [("Header", header), ("Back", back)] {
            #expect(frame.minX >= sidebarRight - 0.5, "\(name) \(frame) starts left of the sidebar edge \(sidebarRight)")
            #expect(frame.maxY <= top + 0.5, "\(name) \(frame) reaches above the window top \(top)")
            for button in window.windowButtonScreenFrames {
                #expect(!frame.intersects(button), "\(name) \(frame) overlaps a window button \(button)")
            }
        }
        #expect(top - back.maxY < window.titleBarHeight, "The capsule left the title-bar band")
    }

    /// Writes a picture of the window, title bar included, to the PNG path in `BT_SETTINGS_CHROME_PNG`, for
    /// a CI job to upload as evidence. AppKit draws behind-window blur and glass only on screen, so these
    /// regions come out flat; the title text and the layout show as they are.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BT_SETTINGS_CHROME_PNG"] != nil))
    func writesAPictureOfTheWindow() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["BT_SETTINGS_CHROME_PNG"])
        let window = try await SettingsChromeWindow(selection: .general, reduceTransparency: nil)
        defer { window.close() }
        let frame = try #require(window.content.superview)
        let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path))
    }
}

/// The Settings window as `showSettings()` builds it, offscreen, after layout.
@MainActor struct SettingsChromeWindow {
    static let title = "BetterTile Settings"

    let model: BetterTileModel
    let host: NSHostingController<AnyView>
    let window: NSWindow
    let content: NSView

    /// - Parameter reduceTransparency: Forces the setting; nil keeps the machine's own. Off by default,
    ///   so the page layer is an AppKit view the checks can find on every runner.
    init(selection: SettingsDestination, size: NSSize = NSSize(width: 1060, height: 704),
         reduceTransparency: Bool? = false) async throws {
        model = makeModel(system: FakeAppWindowSystem())
        var root = AnyView(SettingsTestFactory.makeSettingsView(model: model, openSetup: {}, selection: selection)
            // SwiftUI builds its accessibility tree only while accessibility is in use.
            .environment(\.accessibilityEnabled, true))
        if let reduceTransparency {
            root = AnyView(root.environment(\._accessibilityReduceTransparency, reduceTransparency))
        }
        host = NSHostingController(rootView: root)
        window = SettingsWindowChrome.makeWindow(host: host) { OffscreenTestWindow(contentViewController: $0) }
        window.title = Self.title
        window.isReleasedWhenClosed = false
        window.setContentSize(size)
        window.orderFrontRegardless()
        content = try #require(window.contentView)
        let subtitle = selection == .savedLayouts ? nil : selection.subtitle
        let content = content
        try await waitForSettingsUI("the \(selection.rawValue) page and the split view", in: content, timeout: .seconds(10)) {
            Self.splitView(in: content)?.arrangedSubviews.count ?? 0 >= 2
                && subtitle.map { text in AXProbe.all(under: content).contains { AXProbe.label($0).contains(text) } } ?? true
        }
        turnNativeRunLoop(10, layout: content)
    }

    func close() {
        window.close()
        model.shutdown()
    }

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
