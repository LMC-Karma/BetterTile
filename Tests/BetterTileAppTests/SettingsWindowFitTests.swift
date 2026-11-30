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

    private static func splitView(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView { return split }
        return view.subviews.lazy.compactMap { splitView(in: $0) }.first
    }
}
