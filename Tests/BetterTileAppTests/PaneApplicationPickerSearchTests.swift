import AppKit
import BetterTileCore
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor private func pickerRequest() -> PaneApplicationRequest {
    PaneApplicationRequest(paneID: UUID(), paneNumber: 2, displayID: DisplayID(rawValue: "picker-search"),
                           sessionID: DesktopSessionID(rawValue: UUID()), spaceID: nil, generation: 0,
                           workArea: BTRect(x: 12000, y: 0, width: 1200, height: 800))
}

@MainActor private func present(_ picker: PaneApplicationPopover) {
    picker.presenter.present(anchorFrame: NSRect(x: 12500, y: 740, width: 30, height: 30), paneFrame: nil,
                             screenFrame: NSRect(x: 12000, y: 0, width: 1200, height: 800))
}

@MainActor private func key(_ window: NSWindow, _ text: String, code: UInt16) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
        isARepeat: false, keyCode: code))
}

/// The real picker panel, real keys, and an earlier key panel of the same background application.
@MainActor private final class NativeKeyPicker: OffscreenWorkspaceTestPanel {
    // The panel is far from every display. With a screen it closes as it does for a person: it stays for its exit.
    override var screen: NSScreen? { NSScreen.screens.first }
    override func makeKeyAndOrderFront(_ sender: Any?) { orderFrontRegardless(); makeKey() }
}
@MainActor private final class EarlierKeyPanel: OffscreenTestPanel {
    override var canBecomeKey: Bool { true }
}

@Suite(.appTestApplication, .serialized, .settingsUI) @MainActor struct PaneApplicationPickerSearchTests {
    private func opened() async throws -> (PaneApplicationPopover, DetachedSearchHost) {
        let picker = PaneApplicationPopover(request: pickerRequest(), recentApplications: RecentApplications(defaults: MemoryDefaults()),
                                            panel: OffscreenWorkspaceTestPanel(keyboard: true), now: { 1_000 })
        present(picker)
        // The search takes keys before the field is visible, and before the list of apps is ready.
        try await panelReady(picker.content) { picker.panel.firstResponder is DetachedSearchHost }
        let host = try #require(picker.panel.firstResponder as? DetachedSearchHost)
        return (picker, host)
    }

    @Test func theFirstKeyOpensSearchWithoutMovingThePicker() async throws {
        let (picker, host) = try await opened()
        defer { picker.close() }
        let body = picker.panel.frame
        #expect(body.size == PaneApplicationPicker.size)
        #expect(!host.presentation.isOpen && host.field.currentEditor() == nil)
        try withNativeEventLoop { picker.panel.sendEvent(try key(picker.panel, "c", code: 8)) }
        #expect(host.presentation.isOpen && host.field.stringValue == "c")
        #expect(picker.panel.frame.origin == body.origin && picker.panel.frame.width == body.width)
        #expect(picker.panel.frame.height == body.height + DetachedSearchGeometry.space)

        // Escape clears the text first and closes the picker second.
        try withNativeEventLoop { picker.panel.sendEvent(try key(picker.panel, "\u{1b}", code: 53)) }
        #expect(host.field.stringValue.isEmpty && picker.presenter.isPresented)
        try withNativeEventLoop { picker.panel.sendEvent(try key(picker.panel, "\u{1b}", code: 53)) }
        #expect(!picker.presenter.isPresented)
    }

    @Test func aClickInTheClearGapClosesThePicker() async throws {
        let (picker, host) = try await opened()
        defer { picker.close() }
        let body = picker.panel.frame
        host.focusSearch()
        let pill = NSPoint(x: body.midX, y: body.maxY + DetachedSearchGeometry.space - DetachedSearchGeometry.height / 2)
        try await panelReady(picker.content) { picker.panel.containsSurface(at: pill) }
        func click(_ point: NSPoint) {
            picker.presenter.handleMouseEvent(GlobalGestureEvent(kind: .leftMouseDown,
                position: CoordinateConverter.pointToTopLeft(point, mainScreenFrame: NSScreen.screens.first?.frame ?? .zero),
                button: 0, modifiers: [], timestamp: 0))
        }
        click(pill)
        #expect(picker.presenter.isPresented)
        let gap = NSPoint(x: body.midX, y: body.maxY + 5)
        #expect(picker.panel.frame.contains(gap))
        click(gap)
        #expect(!picker.presenter.isPresented)
    }

}

// These tests require a real key window; run only while the Mac is unattended.
// Add only reviewed real-key or activation cases; keep all other tests in default suites and update NativeLaneMembership.
@Suite(.enabled(if: NativeFocusTestLane.isEnabled, "Requires an unattended Mac; set BETTERTILE_NATIVE_FOCUS_TESTS=1"), .nativeFocus, .appTestApplication, .serialized, .settingsUI)
@MainActor struct NativeFocusPaneApplicationPickerTests {
    @Test func pickerTakesTheFirstKeyInTheBackgroundAndGivesTheKeyboardBack() async throws {
        let earlier = EarlierKeyPanel(contentRect: NSRect(x: 12000, y: 0, width: 300, height: 200),
                                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        earlier.isReleasedWhenClosed = false
        earlier.orderFrontRegardless()
        earlier.makeKey()
        defer { earlier.close() }
        try #require(NSApp.keyWindow === earlier, Comment(rawValue: keyWindowDiagnostics(earlier)))
        let panel = NativeKeyPicker(keyboard: true)
        let picker = PaneApplicationPopover(request: pickerRequest(), recentApplications: RecentApplications(defaults: MemoryDefaults()), panel: panel)
        defer { picker.close() }
        present(picker)
        try #require(NSApp.keyWindow === panel, Comment(rawValue: keyWindowDiagnostics(panel)))
        #expect(!NSRunningApplication.current.isActive)
        try await panelReady(picker.content) { panel.firstResponder is DetachedSearchHost }
        try withNativeEventLoop { NSApp.sendEvent(try key(panel, "c", code: 8)) }
        #expect(panelViews(picker.content, PickerSearchField.self).first?.stringValue == "c")
        #expect(!NSRunningApplication.current.isActive)
        picker.close()
        #expect(panel.isVisible, "The exit plays while the keyboard is already back")
        #expect(!panel.isKeyWindow && NSApp.keyWindow === earlier, Comment(rawValue: keyWindowDiagnostics(earlier)))
        TabbedChooserPresenter.finishLeaving()
        #expect(!panel.isVisible && NSApp.keyWindow === earlier)
        #expect(!NSRunningApplication.current.isActive)
    }
}
