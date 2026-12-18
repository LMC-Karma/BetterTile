import AppKit
import BetterTileCore
import Testing
@testable import BetterTileMacOS

@Test(.macOSTestApplication) @MainActor
func ghostPreviewSkipsUnchangedContentWhenReachingMinimumSize() throws {
    let snapshot = WindowSnapshot(id: WindowID(rawValue: "sample"), processIdentifier: 0, title: "Sample",
                                  frame: BTRect(x: 0, y: 0, width: 400, height: 300),
                                  displayID: DisplayID(rawValue: "display"))
    let view = GhostPreviewView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), snapshot: nil)
    let image = NSImage(size: NSSize(width: 28, height: 28))
    view.update(snapshot: snapshot, size: snapshot.frame.size) { _ in image }
    let labels = view.subviews.compactMap { $0 as? NSTextField }
    let title = try #require(labels.first { $0.stringValue == "Sample" })
    let size = try #require(labels.first { $0.stringValue == "400 × 300" })
    let icon = try #require(view.subviews.compactMap { $0 as? NSImageView }.first)
    let observations = [
        title.observe(\.stringValue) { _, _ in Issue.record("Reassigned the same title") },
        size.observe(\.stringValue) { _, _ in Issue.record("Reassigned the same rounded dimensions") },
        icon.observe(\.image) { _, _ in Issue.record("Reassigned the same icon") },
    ]
    withExtendedLifetime(observations) {
        view.update(snapshot: snapshot, size: BTSize(width: 400.49, height: 299.5), limited: true) { _ in image }
    }
    #expect(view.isLimited)
    #expect(view.tint == .systemOrange)
    #expect(size.textColor == .systemOrange)
}

@Test(.macOSTestApplication) @MainActor
func ghostPreviewRefreshesMetadataAndIconForTheSameProcess() throws {
    var snapshot = WindowSnapshot(id: WindowID(rawValue: "sample"), processIdentifier: 42,
                                  bundleIdentifier: "example.app", title: "Sample",
                                  frame: BTRect(x: 0, y: 0, width: 400, height: 300),
                                  displayID: DisplayID(rawValue: "display"))
    let view = GhostPreviewView(frame: .zero, snapshot: nil)
    let labels = view.subviews.compactMap { $0 as? NSTextField }
    let title = try #require(labels.first { $0.stringValue == "Window" })
    let size = try #require(labels.first { $0.stringValue == "0 × 0" })
    let icon = try #require(view.subviews.compactMap { $0 as? NSImageView }.first)
    let first = NSImage(size: NSSize(width: 28, height: 28))
    let second = NSImage(size: first.size)
    view.update(snapshot: snapshot, size: snapshot.frame.size, limited: true) { _ in first }
    #expect(title.stringValue == "Sample")
    #expect(icon.image === first)

    snapshot.title = ""
    view.update(snapshot: snapshot, size: BTSize(width: 400.5, height: 300.5)) { _ in second }
    #expect(title.stringValue == "example.app")
    #expect(size.stringValue == "401 × 301")
    #expect(icon.image === second)
    #expect(!view.isLimited)
    #expect(view.tint == .controlAccentColor)
    #expect(size.textColor == .secondaryLabelColor)

    snapshot.bundleIdentifier = nil
    view.update(snapshot: snapshot, size: snapshot.frame.size) { _ in nil }
    #expect(title.stringValue == "Window")
    #expect(icon.image == nil)
}
