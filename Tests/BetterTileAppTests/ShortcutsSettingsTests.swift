import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct ShortcutsSettingsTests {
    @Test func masterSwitchUsesTheExistingFieldAndPreservesAssignments() {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let original = model.configuration
        let page = ShortcutsSettings(model: model)
        for enabled in [false, true] {
            page.keyboardShortcutsBinding.wrappedValue = enabled
            #expect(model.configuration.keyboardShortcutsEnabled == enabled)
            #expect(model.configuration.shortcuts == original.shortcuts)
        }
        #expect(model.configuration == original)
    }

    @Test func duplicateRejectionKeepsThePreviousBinding() throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let duplicate = try #require(model.configuration.shortcuts.first { $0.action == .rightHalf }?.shortcut)
        let original = model.configuration
        model.assign(shortcut: duplicate, to: .leftHalf)
        #expect(model.configuration == original)
        let message = try #require(model.statusMessage)
        let host = try SettingsSnapshotHost(
            ShortcutsSettings(model: model, shortcutError: (.leftHalf, message)),
            dark: false, width: 770, height: 900, fitHeight: false)
        defer { host.close() }
        #expect(try host.render().pixelsHigh >= 900)
        #expect(model.configuration == original)
    }

    @Test func rendersAllNineGroupsAndFortyOneActions() throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        #expect(WindowActionGroup.allCases.count == 9)
        #expect(WindowActionGroup.flattenedActions.count == 41)
        #expect(Set(WindowActionGroup.flattenedActions) == Set(WindowAction.allCases))
        let page = ShortcutsSettings(model: model)
        #expect(page.filteredGroups.count == 9)
        #expect(page.filteredGroups.flatMap(page.filteredActions).count == 41)
        for group in WindowActionGroup.allCases {
            #expect(page.isExpanded(group) == (group == .halves || group == .thirds))
        }
        let search = ShortcutsSettings(model: model, search: "left half")
        #expect(search.filteredGroups.flatMap(search.filteredActions) == [.leftHalf])
        #expect(search.isExpanded(.halves))
        #expect(ShortcutsSettings(model: model, search: "no-such-action").filteredGroups.isEmpty)
        let host = try SettingsSnapshotHost(ShortcutsSettings(model: model, expandedGroups: Set(WindowActionGroup.allCases)), dark: false,
                                            width: 770, height: 2600, fitHeight: false)
        defer { host.close() }
        #expect(try host.render().pixelsWide >= 770)
    }

    @Test func inlineKeyCaptureRecordsModifiersAndEscapeCancels() throws {
        let view = InlineKeyCaptureNSView()
        var captured: BetterTileCore.KeyboardShortcut?
        var cancelled = false
        view.capture = { captured = $0 }
        view.cancel = { cancelled = true }
        func event(_ code: UInt16, characters: String) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [.control, .option], timestamp: 0, windowNumber: 0,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code))
        }
        view.keyDown(with: try event(4, characters: "h"))
        #expect(captured == .init(keyCode: 4, modifiers: [.control, .option], keyLabel: "h"))
        let previous = captured
        view.keyDown(with: try event(53, characters: "\u{1b}"))
        #expect(cancelled)
        #expect(captured == previous)
    }

    @Test func nativeSwitchChangesTheSameFieldWithoutChangingBindings() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let bindings = model.configuration.shortcuts
        let host = try SettingsSnapshotHost(ShortcutsSettings(model: model), dark: false,
                                            width: 770, height: 900, fitHeight: false)
        defer { host.close() }
        host.window.setFrameOrigin(CGPoint(x: 12000, y: 0))
        host.window.orderFront(nil)
        func switches(_ view: NSView) -> [NSView] {
            (String(describing: type(of: view)) == "PlatformSwitch" ? [view] : []) + view.subviews.flatMap(switches)
        }
        try await waitForSettingsUI("Shortcuts switch", in: host.view) { switches(host.view).count == 1 }
        let toggle = try #require(switches(host.view).first)
        let frame = try await waitForStableFrame(of: toggle, in: host, "the keyboard shortcuts switch")
        for enabled in [false, true] {
            try performNativeMouseClick(at: host.view.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil), in: host.window)
            try await waitForSettingsUI("switch value \(enabled)", in: host.view) {
                model.configuration.keyboardShortcutsEnabled == enabled
            }
            #expect(model.configuration.shortcuts == bindings)
        }
    }

    /// Without Accessibility, a note under the Shortcuts title says why Try is unavailable; recording stays open.
    @Test(arguments: [false, true])
    func accessibilityNoteFollowsPermission(permission: Bool) async throws {
        let system = FakeAppWindowSystem()
        system.permission = permission
        let model = makeModel(system: system)
        defer { model.shutdown() }
        #expect(model.hasAccessibilityPermission == permission)
        #expect(ShortcutsSettings.accessibilityNote(hasAccessibilityPermission: permission)
            == (permission ? nil : "Trying an action needs Accessibility access. You can still record and change shortcuts."))
        // The probe belongs to this hosted page only. It records each row, and the note, that the page draws.
        let probe = SettingsRowProbe()
        let host = try SettingsSnapshotHost(ShortcutsSettings(model: model).environment(\.settingsRowProbe, probe),
                                            dark: false, width: 770, height: 900, fitHeight: false)
        defer { host.close() }
        try await waitForSettingsUI("the Shortcuts page", in: host.view) {
            probe.densities["BetterTile keyboard shortcuts"] != nil
        }
        #expect(try host.render().pixelsHigh >= 900)
        let note = "Trying an action needs Accessibility access. You can still record and change shortcuts."
        #expect((probe.densities[note] != nil) == !permission, "Drawn: \(probe.densities.keys.sorted())")
    }
}
