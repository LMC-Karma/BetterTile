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
        #expect(model.statusMessage != nil)
    }

    @Test func listsEveryCommandInItsGroup() throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        #expect(Set(WindowActionGroup.flattenedActions) == Set(WindowAction.allCases))
        let page = ShortcutsSettings(model: model)
        #expect(page.filteredGroups().map(\.section) == CommandSection.allCases)
        #expect(Set(page.filteredGroups().flatMap(\.commands))
            == Set(AppCommand.catalog.filter { $0.exclusion(on: .shortcut) == nil } + [.desktop(1)]))
        for group in CommandSection.allCases {
            #expect(page.isExpanded(group) == (group == .halves || group == .thirds))
        }
        let search = ShortcutsSettings(model: model, search: "left half")
        #expect(search.filteredGroups().flatMap(\.commands) == [.window(.leftHalf)])
        #expect(search.isExpanded(.halves))
        #expect(ShortcutsSettings(model: model, search: "no-such-action").filteredGroups().isEmpty)
        // A stored number adds one row, not every number below it. A damaged file can hold a huge one.
        model.commandSettings.update { $0.shortcuts["desktop.number:400"] = .init(keyCode: 45, modifiers: [.command, .option], keyLabel: "N") }
        #expect(page.filteredGroups().first { $0.section == .desktops }?.commands.filter { if case .desktop = $0 { true } else { false } }
            == [.desktop(1), .desktop(400)])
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

    /// The keys of the wheel cannot be a part of a shortcut. The row says so in plain words.
    @Test(arguments: [false, true]) func aCommandIsRecordedInItsRow(usesWheelKeys: Bool) throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.updateConfiguration {
            $0.layoutWheel.isEnabled = true
            $0.layoutWheel.triggers = LayoutWheelTriggers(modifiers: [.control, .option, .shift])
        }
        let next = AppCommand.action(.nextDesktop)
        let host = try SettingsSnapshotHost(ShortcutsSettings(model: model, expandedGroups: [.desktops], recordingAction: next),
                                            dark: false, width: 770, height: 900, fitHeight: false)
        defer { host.close() }
        func all<V: NSView>(_ type: V.Type, _ view: NSView) -> [V] {
            ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { all(type, $0) }
        }
        host.settle()
        let page = try #require(all(NSScrollView.self, host.view).first?.documentView), height = page.frame.height
        let capture = try #require(all(InlineKeyCaptureNSView.self, host.view).first)
        let modifiers: NSEvent.ModifierFlags = usesWheelKeys ? [.control, .option, .shift] : [.command, .option]
        capture.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: "j", charactersIgnoringModifiers: "j", isARepeat: false, keyCode: 38)))
        host.settle()
        if usesWheelKeys {
            #expect(model.shortcut(for: next) == nil)
            #expect(page.frame.height > height + 20, "The reason is on the page")
            #expect(model.setShortcut(.init(keyCode: 38, modifiers: [.control, .option, .shift], keyLabel: "J"), for: next)
                == "Conflicts with the Layout Wheel. Holding ⌃⌥⇧ opens it, so a shortcut cannot include ⌃⌥⇧. Choose another shortcut.")
        } else {
            #expect(model.shortcut(for: next)?.keyCode == 38 && page.frame.height == height)
        }
    }

    enum Recorder: CaseIterable { case shortcuts, savedLayout }

    /// Every shortcut is off during a recording. No key can end it after the user left the window.
    @Test(arguments: Recorder.allCases, [NSWindow.willCloseNotification, NSApplication.didResignActiveNotification])
    func aRecordingEndsWhenTheUserLeaves(_ recorder: Recorder, _ leaving: Notification.Name) async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let model = f.model, registered = f.hotKeys.registered.count
        try #require(registered > 0)
        let page = switch recorder {
        case .shortcuts: AnyView(ShortcutsSettings(model: model, recordingAction: .window(.leftHalf)))
        case .savedLayout: AnyView(SavedLayoutAnywhereSettings(model: model, file: f.url.lastPathComponent).environment(\.accessibilityEnabled, true))
        }
        let host = try SettingsSnapshotHost(page, dark: false, width: 770, height: 900, fitHeight: false)
        defer { host.close() }
        if recorder == .shortcuts { model.setShortcutCaptureActive(true) } else {
            let field = try #require(AXProbe.all(under: host.view).first { AXProbe.label($0) == "Record shortcut" })
            #expect(AXProbe.press(field))
        }
        try await waitForSettingsUI("the recording", in: host.view) { host.window.firstResponder is InlineKeyCaptureNSView }
        // An alert over the recording takes the keyboard for a moment. The recording goes on.
        let alert = OffscreenTestWindows.panel()
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: alert)
        #expect(model.isShortcutCaptureActive && f.hotKeys.registered.isEmpty)

        if leaving == NSWindow.willCloseNotification { host.window.close() } else { NotificationCenter.default.post(name: leaving, object: NSApp) }
        try #require(!model.isShortcutCaptureActive && f.hotKeys.registered.count == registered)
        try await waitForSettingsUI("the end of the recording", in: host.view) { !(host.window.firstResponder is InlineKeyCaptureNSView) }
    }

}
