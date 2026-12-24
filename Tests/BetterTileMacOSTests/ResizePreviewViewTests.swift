import AppKit
import BetterTileCore
import Testing
@testable import BetterTileMacOS

@MainActor private func makePreview(width: CGFloat = 400, height: CGFloat = 300, radius: CGFloat = 16) -> ResizePreviewView {
    _ = NSApplication.shared
    let view = ResizePreviewView(frame: CGRect(x: 0, y: 0, width: width, height: height), cornerRadius: radius)
    view.displayOptions = { (false, false) }
    return view
}

/// A text layer ignores `foregroundColor` for an attributed string, which
/// drew black labels on the dark fill.
@Test(.macOSTestApplication) @MainActor
func resizePreviewLabelsUseTheAppearanceTextColour() throws {
    for (name, expectsLight) in [(NSAppearance.Name.darkAqua, true), (.aqua, false)] {
        let view = makePreview()
        view.appearance = NSAppearance(named: name)
        view.update(title: "Sample", icon: nil, size: BTSize(width: 400, height: 300), limited: false)
        #expect(view.titleLayer.string is String && view.sizeLayer.string is String)
        let title = try #require(view.titleLayer.foregroundColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.deviceRGB) })
        let fill = try #require(view.layer?.backgroundColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.deviceRGB) })
        #expect((title.brightnessComponent > 0.5) == expectsLight, "\(name.rawValue) title colour")
        #expect((fill.brightnessComponent < 0.5) == expectsLight, "\(name.rawValue) fill colour")
        #expect(fill.alphaComponent >= 0.8)
    }
}
