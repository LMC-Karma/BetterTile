import AppKit
import BetterTileCore
import SwiftUI
import Synchronization
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@Suite(.appTestApplication, .serialized, .settingsUI) @MainActor struct MenuPanelModePickerTests {
    private func key(_ code: UInt16) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
    }

    @Test func arrowsMoveFocusWithoutChangingModeAndActivationSelects() throws {
        _ = NSApplication.shared
        let control = MenuPanelModeControl(selection: .manual)
        var choices: [LayoutMode] = []
        control.onSelect = { choices.append($0); control.setSelection($0) }
        control.fullKeyboardAccess = { true }
        let window = OffscreenTestWindow(contentRect: NSRect(x: 12000, y: 0, width: 284, height: 24),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = control
        defer { window.close() }
        #expect(control.buttons.map(\.acceptsFirstResponder) == [true, false, false])
        #expect(window.makeFirstResponder(control.buttons[0]))
        window.recalculateKeyViewLoop()
        window.selectNextKeyView(nil)
        #expect(window.firstResponder === control.buttons[0]) // One Tab stop, with wraparound.
        control.buttons[0].keyDown(with: try key(124)) // Right
        #expect(control.selection == .manual && window.firstResponder === control.buttons[1])
        #expect(control.buttons.map(\.acceptsFirstResponder) == [false, true, false])
        control.buttons[1].keyDown(with: try key(125)) // Down
        control.buttons[2].keyDown(with: try key(124)) // Right at the end
        #expect(control.selection == .manual && window.firstResponder === control.buttons[2])
        #expect(control.buttons.map(\.acceptsFirstResponder) == [false, false, true])
        #expect(choices.isEmpty) // Traversing Adaptive must never retile the desktop.
        window.selectNextKeyView(nil)
        #expect(window.firstResponder === control.buttons[2])
        try withNativeEventLoop { control.buttons[2].keyDown(with: try self.key(49)) } // Space selects Tabbed directly.
        #expect(choices == [.tabbed] && control.selection == .tabbed)
        control.buttons[2].keyDown(with: try key(123)) // Left
        control.buttons[1].keyDown(with: try key(126)) // Up
        #expect(control.selection == .tabbed && window.firstResponder === control.buttons[0])
        #expect(choices == [.tabbed])
        try withNativeEventLoop { control.buttons[0].keyDown(with: try self.key(36)) } // Return
        try withNativeEventLoop { control.buttons[0].keyDown(with: try self.key(76)) } // Keypad Enter
        #expect(choices == [.tabbed, .manual, .manual])
        control.fullKeyboardAccess = { false }
        #expect(control.buttons.allSatisfy { !$0.acceptsFirstResponder })
        control.fullKeyboardAccess = { true }
        control.buttons[0].isEnabled = false
        #expect(!control.buttons[0].acceptsFirstResponder)
        #expect(!window.isVisible && !window.isKeyWindow, Comment(rawValue: keyWindowDiagnostics(window)))
    }

    @Test func hostedBindingSnapsBackWhenTheModelRefusesAMode() throws {
        _ = NSApplication.shared
        var selected = LayoutMode.manual
        let acceptsRequest = Mutex(false)
        var requests: [LayoutMode] = []
        let binding = Binding(get: { selected }, set: { mode in
            requests.append(mode)
            if acceptsRequest.withLock({ $0 }) { selected = mode }
        })
        let host = NSHostingView(rootView: MenuPanelModePicker(selection: binding).frame(width: 284))
        host.frame = NSRect(x: 0, y: 0, width: 284, height: 40)
        host.layoutSubtreeIfNeeded()
        let control = try #require(findControl(in: host))
        try performNativeClick(control.buttons[2])
        #expect(requests == [.tabbed] && selected == .manual)
        #expect(control.selection == .manual && control.buttons[0].isSelected)
        acceptsRequest.withLock { $0 = true }
        try performNativeClick(control.buttons[1])
        #expect(requests == [.tabbed, .bento] && selected == .bento)
        #expect(control.selection == .bento && control.buttons[1].isSelected)
    }

    private func findControl(in view: NSView) -> MenuPanelModeControl? {
        if let control = view as? MenuPanelModeControl { return control }
        return view.subviews.lazy.compactMap { findControl(in: $0) }.first
    }

}
