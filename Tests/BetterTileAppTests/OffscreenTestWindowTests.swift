import AppKit
import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

// These tests require a real key window; run only while the Mac is unattended.
// Add only reviewed real-key or activation cases; keep all other tests in default suites and update NativeLaneMembership.
@Suite(.enabled(if: NativeFocusTestLane.isEnabled, "Requires an unattended Mac; set BETTERTILE_NATIVE_FOCUS_TESTS=1"), .nativeFocus)
@MainActor struct NativeFocusOffscreenTestWindowTests {
    @Test(.appTestApplication, .settingsUI) @MainActor func offscreenTestWindowsKeepRealOrderingAndKeyStatus() throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.first)
        for mask: NSWindow.StyleMask in [[.borderless], [.titled, .closable]] {
            let window = OffscreenTestWindow(contentRect: screen.visibleFrame.insetBy(dx: 100, dy: 100),
                                             styleMask: mask, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.orderFrontForTesting()
            #expect(window.isVisible)
            OffscreenTestWindows.check(window)
            window.setFrame(screen.visibleFrame, display: true)
            OffscreenTestWindows.check(window)
        }
        let strip = OffscreenTestWindows.tabbedPanel()
        strip.isReleasedWhenClosed = false
        defer { strip.close() }
        let productionStrip = try #require(strip as? TabbedStripPanel)
        #expect(!strip.canBecomeKey)
        productionStrip.allowsKeyboardFocus = true
        #expect(strip.canBecomeKey)
        strip.setFrame(screen.visibleFrame.insetBy(dx: 100, dy: 100), display: false)
        strip.makeKeyAndOrderFrontForTesting()
        #expect(strip.isVisible)
        #expect(strip.isKeyWindow, Comment(rawValue: keyWindowDiagnostics(strip)))
        strip.orderOutForTesting()
        OffscreenTestWindows.check(strip)
    }
}
