import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI
import Testing
@testable import BetterTileApp

/// Offscreen renders of the layout and mode icons at the sites that the existing page snapshots do not
/// cover. With `BT_SNAPSHOT_DIR` set, each case also writes a PNG there. Without it, the cases check
/// the structure only.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct LayoutGlyphSiteSnapshotTests {
    nonisolated static let directory = ProcessInfo.processInfo.environment["BT_SNAPSHOT_DIR"]
    nonisolated static let themes: [Bool] = directory == nil ? [false] : [false, true]

    private func write(_ bitmap: NSBitmapImageRep, _ name: String, dark: Bool) throws {
        guard let directory = Self.directory else { return }
        let folder = URL(filePath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
    }

    private static let symbolPairs: [(LayoutGlyph, String)] = [
        (.layout(.single), "rectangle"), (.layout(.columns), "rectangle.3.group"), (.layout(.rows), "rectangle.3.group"),
        (.layout(.focus), "rectangle.3.group"), (.layout(.grid), "square.grid.2x2"), (.mode(.manual), "rectangle.on.rectangle"),
        (.mode(.bento), "arrow.left.and.right"), (.mode(.tabbed), "macwindow"), (.layouts, "rectangle.stack"),
    ]

    /// Native rendering check: every icon beside its SF Symbol pairing at 13, 16, 18 and 24 points, and the
    /// numbered and plain Settings sizes.
    private struct Sheet: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                ForEach([13.0, 16, 18, 24], id: \.self) { size in
                    HStack(spacing: 14) {
                        Text("\(Int(size)) pt").font(.system(size: 10)).frame(width: 34, alignment: .leading)
                        ForEach(Array(LayoutGlyphSiteSnapshotTests.symbolPairs.enumerated()), id: \.offset) { _, pair in
                            HStack(spacing: 4) {
                                Image(systemName: pair.1).font(.system(size: size, weight: .regular))
                                LayoutGlyphView(pair.0, size: CGFloat(LayoutGlyph.canvasSize(besideSymbolSize: size)))
                            }
                            .frame(width: 70)
                        }
                    }
                }
                Text("Semibold, wheel sizes 20.2 and 22.8 pt, and 30.4 pt fan size").font(.system(size: 10))
                HStack(spacing: 14) {
                    ForEach(LayoutGlyph.all, id: \.self) { LayoutGlyphView($0, size: 22.8, weight: .semibold) }
                    ForEach(LayoutGlyph.all, id: \.self) { LayoutGlyphView($0, size: 30.4, weight: .semibold) }
                }
                Text("Settings 52 pt and Gallery 66 pt, Regular. Numbers only in the first row.").font(.system(size: 10))
                HStack(spacing: 14) {
                    ForEach(TabbedPreset.allCases, id: \.self) { LayoutGlyphView(.layout($0), size: 52, numbered: true).foregroundStyle(.secondary) }
                    ForEach(LayoutMode.availableModes, id: \.self) { LayoutGlyphView(.mode($0), size: 52).foregroundStyle(Color.accentColor) }
                }
                HStack(spacing: 14) {
                    ForEach(TabbedPreset.allCases, id: \.self) { LayoutGlyphView(.layout($0), size: 66).foregroundStyle(.secondary) }
                }
            }
            .padding(20)
        }
    }

}

private extension NSView {
    func firstDescendant<T: NSView>(of type: T.Type) -> T? {
        if let match = self as? T { return match }
        for subview in subviews { if let match = subview.firstDescendant(of: type) { return match } }
        return nil
    }
}

@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct LayoutGlyphRenderingTests {
    @Test func shapeMenuItemsCarryTemplateImages() throws {
        _ = NSApplication.shared
        var chosen: [TabbedPreset] = []
        let items = SavedLayoutSettings.shapeMenuItems { chosen.append($0) }
        let anchor = AnchoredMenu()
        let menu = anchor.makeMenu(items)
        defer { withExtendedLifetime(anchor) {} }
        #expect(menu.items.count == TabbedPreset.allCases.count)
        for (item, preset) in zip(menu.items, TabbedPreset.allCases) {
            let image = try #require(item.image, "\(item.title) has no image")
            #expect(image.isTemplate)
            #expect(abs(image.size.width - 17.71) < 0.001)
            #expect(item.isEnabled)
            #expect(image === LayoutGlyph.layout(preset).templateImage(canvasSize: CGFloat(LayoutGlyph.canvasSize(besideSymbolSize: 14))))
        }
        #expect(menu.items.map(\.title) == ["Single Pane", "2 Columns", "2 Rows", "Main + 2", "2×2 Grid"])
        let focus = menu.items[3]
        #expect(NSApp.sendAction(try #require(focus.action), to: focus.target, from: focus))
        #expect(chosen == [.focus])
    }

    /// A page that owns its anchor in `@State` and whose menu closures capture the page, as Saved Layouts does.
    private final class Weak<T: AnyObject> { weak var value: T? }
    private final class PageBox { var open: (() -> Void)?; var sealed = false }

    private struct Page: View {
        let editor: SavedLayoutEditor
        let box: PageBox
        let weakAnchor: Weak<AnchoredMenu>
        @State private var anchor = AnchoredMenu { _, _, _ in }

        var body: some View {
            weakAnchor.value = anchor
            if !box.sealed { box.open = { open() } }
            return Color.clear.frame(width: 40, height: 20).background { AnchoredMenuView(anchor: anchor) }
        }

        func open() {
            // The same call the page's button makes. The closure captures this view, and the view owns the anchor.
            anchor.show(SavedLayoutSettings.shapeMenuItems(current: "2 Columns") { _ in _ = editor })
        }
    }

    @Test(arguments: [false, true]) func showingTheShapeMenuDoesNotKeepThePageAlive(show: Bool) throws {
        _ = NSApplication.shared
        let weakAnchor = Weak<AnchoredMenu>()
        weak var weakEditor: SavedLayoutEditor?
        try autoreleasepool {
            let editor = SavedLayoutEditor(files: .init(directory: FileManager.default.temporaryDirectory))
            weakEditor = editor
            let box = PageBox()
            let host = try SettingsSnapshotHost(Page(editor: editor, box: box, weakAnchor: weakAnchor), dark: false, width: 80, height: 40, fitHeight: false)
            host.settle()
            let open = try #require(box.open)
            if show {
                open()
                open() // Showing twice must not stack closures either.
            }
            box.sealed = true
            box.open = nil
            host.window.contentView = nil
            host.close()
        }
        // SwiftUI releases its view graph on the next run loop turns.
        turnNativeRunLoop(20, each: 0.02) { weakAnchor.value != nil || weakEditor != nil }
        #expect(weakAnchor.value == nil, "The anchor outlived its page")
        #expect(weakEditor == nil, "The page state outlived its page")
    }

    nonisolated static let directory = ProcessInfo.processInfo.environment["BT_SNAPSHOT_DIR"]
    nonisolated static let themes: [Bool] = directory == nil ? [false] : [false, true]

    private func write(_ bitmap: NSBitmapImageRep, _ directory: String, _ name: String, dark: Bool) throws {
        let folder = URL(filePath: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
    }
}
