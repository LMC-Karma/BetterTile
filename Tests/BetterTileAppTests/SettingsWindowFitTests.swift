import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

/// The Settings window keeps a page area of at least 980 × 640 pt, and a page may never ask for
/// more. A taller minimum made SwiftUI centre the oversized content in a smaller window, which
/// pushed the sidebar and the page header up under the title bar, out of reach.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct SettingsWindowFitTests {
    @Test(arguments: SettingsDestination.allCases)
    func everyPageFitsTheSmallestPageArea(page: SettingsDestination) {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let host = NSHostingController(rootView: SettingsTestFactory.makeSettingsView(
            model: model, openSetup: {}, selection: page))
        let minimum = host.sizeThatFits(in: .zero)
        #expect(minimum.width <= 980)
        #expect(minimum.height <= 640)
    }

    /// The header caption beside New Layout once reported one word per line at zero width,
    /// which gave the page a minimum height of about 900 pt.
    @Test func theSavedLayoutsPageWithALibraryHasNoTallMinimum() throws {
        let fixture = try SavedLayoutActionFixture()
        defer { fixture.close() }
        let editor = SavedLayoutEditor(files: fixture.files)
        editor.refreshLibrary()
        #expect(editor.load(fixture.url))
        let host = NSHostingController(rootView: SavedLayoutSettings(editor: editor, model: fixture.model))
        #expect(host.sizeThatFits(in: .zero).height < 300)
    }

    /// The window the app builds, at the owner's 1060 × 704: with a layout library, moving between
    /// Saved Layouts and General keeps the split view exactly inside the window, so neither page
    /// header slides up under the title bar.
    @Test func theSplitViewStaysInsideTheOwnersWindowAcrossPages() throws {
        let fixture = try SavedLayoutActionFixture()
        defer { fixture.close() }
        let editor = SavedLayoutEditor(files: fixture.files)
        editor.refreshLibrary()
        #expect(editor.load(fixture.url))
        let host = NSHostingController(rootView: SettingsTestFactory.makeSettingsView(
            model: fixture.model, openSetup: {}, selection: .savedLayouts, layoutEditor: editor))
        let window = OffscreenTestWindow(contentViewController: host)
        defer { window.close() }
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1060, height: 704))
        window.orderFrontRegardless()
        let content = try #require(window.contentView)
        for page in [SettingsDestination.savedLayouts, .general, .savedLayouts] {
            fixture.model.requestedSettingsDestination = page
            turnNativeRunLoop(10, layout: content)
            let split = try #require(Self.splitView(in: content))
            let frame = split.convert(split.bounds, to: content)
            #expect(content.bounds.height == 704, "\(page)")
            #expect(abs(frame.height - content.bounds.height) < 0.5, "\(page): split view \(frame.height) pt")
            #expect(abs(frame.minY - content.bounds.minY) < 0.5, "\(page)")
        }
    }

    /// The page header sits in the title-bar band, as in the approved design, and a click on Back
    /// lands on the page, not on the title bar. In an inactive window the first real click only
    /// activates it, as with any native button, so Back stays unpressed. (Test windows cannot be
    /// made active, so a real click in an active window is a live check.)
    @Test func theHeaderSitsInTheTitleBarBandAndTakesClicks() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let host = NSHostingController(rootView: SettingsTestFactory.makeSettingsView(
            model: model, openSetup: {}, selection: .general).environment(\.accessibilityEnabled, true))
        let window = OffscreenTestWindow(contentViewController: host)
        defer { window.close() }
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1060, height: 704))
        window.orderFrontRegardless()
        let content = try #require(window.contentView)
        let frameView = try #require(content.superview)
        let titleBar = window.frame.height - window.contentLayoutRect.height
        func element(_ label: String) -> NSObject? {
            AXProbe.all(under: content).first { AXProbe.label($0).contains(label) }
        }
        try await waitForSettingsUI("the General header", in: content, timeout: .seconds(10)) {
            element(SettingsDestination.general.subtitle) != nil
        }
        // Capitals of the 20 pt title start about 14 pt below the window top, inside the band.
        let header = AXProbe.frame(try #require(element(SettingsDestination.general.subtitle)))
        let headerTop = window.frame.maxY - header.maxY
        #expect(headerTop >= 6 && headerTop <= 14, "Header top \(headerTop) pt below the window top")
        #expect(headerTop < titleBar, "Header top \(headerTop) pt, title bar \(titleBar) pt")

        model.requestedSettingsDestination = .shortcuts
        try await waitForSettingsUI("the Shortcuts header", in: content, timeout: .seconds(10)) {
            element(SettingsDestination.shortcuts.subtitle) != nil
        }
        let back = AXProbe.frame(try #require(AXProbe.all(under: content).first { AXProbe.label($0) == "Back" }))
        let capsuleTop = window.frame.maxY - back.maxY
        #expect(capsuleTop < titleBar, "Back button top \(capsuleTop) pt is below the \(titleBar) pt title bar")
        let point = window.convertPoint(fromScreen: NSPoint(x: back.midX, y: back.midY))
        let hit = try #require(frameView.hitTest(frameView.convert(point, from: nil)))
        #expect(hit.isDescendant(of: content), "The click lands on \(type(of: hit)), not on the page")
        #expect(!NSApp.isActive || !window.isKeyWindow)
        try performNativeMouseClick(at: point, in: window)
        turnNativeRunLoop(20, layout: content)
        #expect(element(SettingsDestination.shortcuts.subtitle) != nil, "The activating click pressed Back")
        // The button itself still works.
        #expect(AXProbe.press(try #require(AXProbe.all(under: content).first { AXProbe.label($0) == "Back" })))
        try await waitForSettingsUI("General after Back", in: content, timeout: .seconds(10)) {
            element(SettingsDestination.general.subtitle) != nil && element(SettingsDestination.shortcuts.subtitle) == nil
        }
    }

    /// Dragging the sidebar divider fully left, or toggling the sidebar, never resizes the window
    /// and never hides the sidebar.
    @Test func theSidebarDividerNeverResizesTheWindow() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let host = NSHostingController(rootView: SettingsTestFactory.makeSettingsView(
            model: model, openSetup: {}, selection: .general))
        let window = OffscreenTestWindow(contentViewController: host)
        defer { window.close() }
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1060, height: 812))
        window.orderFrontRegardless()
        let content = try #require(window.contentView)
        turnNativeRunLoop(20, layout: content)
        let split = try #require(Self.splitView(in: content))
        let before = window.frame
        func sidebarWidth() -> CGFloat { split.arrangedSubviews.first?.frame.width ?? 0 }
        #expect(sidebarWidth() >= 198)
        for position in [CGFloat(0), 40, 120] {
            split.setPosition(position, ofDividerAt: 0)
            turnNativeRunLoop(20, layout: content)
            #expect(window.frame.size == before.size, "Divider at \(position): window \(window.frame.size), was \(before.size)")
            #expect(sidebarWidth() >= 198, "Divider at \(position): sidebar \(sidebarWidth()) pt")
        }
        let controller = try #require(split.delegate as? NSSplitViewController)
        controller.toggleSidebar(nil)
        turnNativeRunLoop(30, layout: content)
        #expect(window.frame.size == before.size, "Toggle: window \(window.frame.size), was \(before.size)")
        #expect(sidebarWidth() >= 198, "Toggle: sidebar \(sidebarWidth()) pt")
    }

    private static func splitView(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView { return split }
        return view.subviews.lazy.compactMap { splitView(in: $0) }.first
    }
}
