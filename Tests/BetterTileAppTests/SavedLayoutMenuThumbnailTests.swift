import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@Suite(.appTestApplication) @MainActor struct SavedLayoutMenuThumbnailTests {
    typealias Metrics = SavedLayoutMenuThumbnailMetrics

    nonisolated static func columns(_ ratios: [Double], _ apps: [String]) -> SavedLayoutDocument {
        let ids = apps.indices.map { "s\($0)" }
        return .init(name: "Columns", mode: .bento,
                     layout: .split(axis: .vertical, ratios: ratios, children: ids.map { .slot($0) }),
                     slots: zip(ids, apps).map { .init(id: $0, bundleID: $1) })
    }

    nonisolated static let shapes: [(String, SavedLayoutDocument)] = [
        ("two panes", columns([0.5, 0.5], ["com.apple.Safari", "com.apple.Notes"])),
        ("three columns", columns([0.34, 0.33, 0.33], ["com.apple.iBooksX", "com.apple.Safari", "com.apple.Preview"])),
        ("three panes", .init(name: "Research", mode: .bento,
            layout: .split(axis: .vertical, ratios: [0.6, 0.4], children: [.slot("a"),
                .split(axis: .horizontal, ratios: [0.5, 0.5], children: [.slot("b"), .slot("c")])]),
            slots: [.init(id: "a", bundleID: "com.apple.Safari"), .init(id: "b", bundleID: "com.apple.Preview"),
                    .init(id: "c", prefer: [.group("Browser")])])),
        ("grid", .init(name: "Inbox", mode: .bento,
            layout: .split(axis: .vertical, ratios: [0.5, 0.5], children: [
                .split(axis: .horizontal, ratios: [0.5, 0.5], children: [.slot("a"), .slot("b")]),
                .split(axis: .horizontal, ratios: [0.5, 0.5], children: [.slot("c"), .slot("d")])]),
            slots: ["a", "b", "c", "d"].map { .init(id: $0, bundleID: "com.example.\($0)") })),
        ("manual", .init(name: "Manual", mode: .manual,
            slots: [.init(id: "a", bundleID: "com.apple.Safari"), .init(id: "b", bundleID: "com.apple.Notes")],
            windows: [.init(slot: "a", rect: .init(x: 0.05, y: 0.1, width: 0.5, height: 0.7)),
                      .init(slot: "b", rect: .init(x: 0.6, y: 0.3, width: 0.35, height: 0.6))]))
    ]

    nonisolated static let fourColumns = columns([0.25, 0.25, 0.25, 0.25], ["com.apple.Safari", "com.apple.Notes", "com.apple.mail", "com.apple.Preview"])

    /// A cache with fake app locations, so tests control installs, updates and icon art.
    final class FakeApps {
        var installed: Set<String>
        var modified: [String: Date] = [:]
        var loads: [String] = []
        init(_ installed: Set<String>) { self.installed = installed }
        @MainActor func cache(capacity: Int = SavedLayoutMenuIconCache.defaultCapacity,
                              art: @escaping (String) -> NSImage = { _ in SavedLayoutMenuThumbnailTests.solid(SavedLayoutMenuThumbnailTests.red) }) -> SavedLayoutMenuIconCache {
            SavedLayoutMenuIconCache(capacity: capacity,
                locate: { [self] id in installed.contains(id) ? URL(filePath: "/Applications/\(id).app") : nil },
                modificationDate: { [self] url in modified[url.deletingPathExtension().lastPathComponent] },
                load: { [self] url in
                    let id = url.deletingPathExtension().lastPathComponent
                    loads.append(id); return art(id)
                })
        }
    }

    nonisolated static func solid(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in color.setFill(); rect.fill(); return true }
    }

    @Test func theCacheEvictsTheLeastRecentlyUsedIconAtItsCapacity() throws {
        let apps = FakeApps(["a", "b", "c", "d"])
        let cache = apps.cache(capacity: 3)
        let a = try #require(cache.icon(for: "a", dark: false))
        _ = cache.icon(for: "b", dark: false); _ = cache.icon(for: "c", dark: false)
        #expect(cache.icon(for: "a", dark: false) === a) // a is now the most recent; b is the oldest.
        _ = cache.icon(for: "d", dark: false)
        #expect(cache.count == 3)
        #expect(cache.icon(for: "a", dark: false) === a && cache.icon(for: "c", dark: false) != nil)
        #expect(apps.loads == ["a", "b", "c", "d"])
        _ = cache.icon(for: "b", dark: false)
        #expect(apps.loads == ["a", "b", "c", "d", "b"] && cache.count == 3)
    }

    // MARK: Drawing

    /// Renders the menu picture at 2x. Canvas point (x, y) is pixel ((x + 4) × 2, (y + 4) × 2).
    static func render(_ document: SavedLayoutDocument, cache: SavedLayoutMenuIconCache, dark: Bool = false) -> NSBitmapImageRep? {
        let renderer = ImageRenderer(content: SavedLayoutThumbnail(document: document, style: .menu)
            .frame(width: Metrics.size.width, height: Metrics.size.height)
            .environment(\.savedLayoutMenuIcons, cache).environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = 2
        return renderer.cgImage.map { NSBitmapImageRep(cgImage: $0) }
    }

    static func color(_ bitmap: NSBitmapImageRep, _ point: CGPoint) -> NSColor? {
        bitmap.colorAt(x: Int(((point.x + Metrics.padding) * 2).rounded(.down)), y: Int(((point.y + Metrics.padding) * 2).rounded(.down)))?
            .usingColorSpace(.sRGB)
    }

    /// Same pure test colour. Rendering's colour matching can move a channel by up to about 0.25, so the tolerance is 0.3;
    /// the test colours differ by a whole channel.
    static func matches(_ color: NSColor?, _ target: NSColor) -> Bool {
        guard let color, let target = target.usingColorSpace(.sRGB) else { return false }
        return abs(color.redComponent - target.redComponent) < 0.3 && abs(color.greenComponent - target.greenComponent) < 0.3
            && abs(color.blueComponent - target.blueComponent) < 0.3 && color.alphaComponent > 0.96
    }

    static func distance(_ a: NSColor?, _ b: NSColor?) -> CGFloat {
        guard let a, let b else { return 0 }
        return max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent), abs(a.blueComponent - b.blueComponent))
    }

    static let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    static let green = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
    static let palette: [String: NSColor] = ["com.apple.Safari": red, "com.apple.Notes": green, "com.apple.Preview": NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1),
        "com.apple.mail": NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1), "com.apple.iCal": NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1),
        "com.apple.iBooksX": NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1)]

    static func paletteCache() -> SavedLayoutMenuIconCache {
        FakeApps(Set(palette.keys)).cache(art: { solid(palette[$0] ?? .black) })
    }

    static func pixels(_ view: some View, dark: Bool) throws -> Data {
        let renderer = ImageRenderer(content: view.frame(width: 42, height: 30).environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        return try #require(image.dataProvider?.data as Data?)
    }
}

