import AppKit
import BetterTileCore
import Testing
@testable import BetterTileMacOS

@Test(.macOSTestApplication, .macOSUI) @MainActor func tabbedGalleryRecognizesCustomGeometryAndKeyboardFocusPreviews() throws {
    _ = NSApplication.shared
    var state = TabbedLayoutState(preset: .columns)
    let bounds = BTRect(x: 0, y: 0, width: 1000, height: 800)
    let branch = try #require(state.dividers(in: bounds).first?.branchID)
    let adjusted = state.adjustDivider(branch, by: 0.1, in: bounds)
    #expect(adjusted)
    #expect(TabbedLayoutGallery.currentPreset(for: state) == nil)
    var previews: [TabbedPreset?] = []
    let gallery = TabbedLayoutGallery(state: state, onPreview: { preset, _ in previews.append(preset) }, onApply: { _, _ in })
    defer { gallery.cancel() }
    #expect(gallery.content.selected == nil)
    #expect(!gallery.content.applyButton.isEnabled)
    let window = NSWindow(contentRect: NSRect(x: 12000, y: 0, width: 366, height: 402),
                          styleMask: [.titled], backing: .buffered, defer: false)
    defer { window.orderOutForTesting() }
    window.contentView = gallery.content
    #expect(window.makeFirstResponder(gallery.content.choices[1]))
    #expect(previews.last == .columns)
    #expect(gallery.content.selected == nil) // Focusing previews without selecting.
    let arrow = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil,
                                            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124))
    gallery.content.choices[1].keyDown(with: arrow)
    #expect(window.firstResponder === gallery.content.choices[2])
    #expect(previews.last == .rows)
    try performNativeClick(gallery.content.choices[2])
    #expect(gallery.content.selected == .rows)
    #expect(gallery.content.applyButton.isEnabled)
}

