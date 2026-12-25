// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
@testable import BetterTileMacOS
import SwiftUI
import Testing
@testable import BetterTileApp
@testable import BetterTileCore

@MainActor @Suite(.appTestApplication, .settingsUI) struct LayoutWheelPresetCardTests {
    /// The row in a window of its own, with real clicks and keys.
    @MainActor final class Stage {
        let model: BetterTileModel
        let frames = SettingsFrameProbe()
        let host: SettingsSnapshotHost
        let page = Page()

        /// A page that can go away, as when the user opens another one.
        @MainActor @Observable final class Page { var isShown = true }
        private struct Content: View {
            let page: Page, model: BetterTileModel
            var body: some View { if page.isShown { SettingsGroup { LayoutWheelPresetRow(model: model) } } }
        }

        convenience init(presets: Int = 3) throws {
            let model = makeModel(system: FakeAppWindowSystem())
            for index in 3..<max(3, presets) { model.changeWheelPresets { $0.addPreset(named: "Preset \(index + 1)") } }
            model.activateWheelPreset(LayoutWheelPreset.builtIns[0].id)
            try self.init(model: model)
        }

        init(model: BetterTileModel) throws {
            self.model = model
            host = try SettingsSnapshotHost(Content(page: page, model: model).environment(\.settingsFrameProbe, frames),
                                            dark: false, width: 722, height: 260, fitHeight: false)
            // Clicks need a window that is on, and this place is on no display.
            host.window.setFrameOrigin(CGPoint(x: 12000, y: 0))
            host.window.orderFrontForTesting()
            host.settle()
        }

        var presets: [LayoutWheelPreset] { model.commandSettings.settings.presets }
        var active: String { model.commandSettings.settings.active.name }
        func close() { host.close(); model.shutdown() }

        /// - Parameter fromBottom: The distance of the click from the card's lower edge. The name is there.
        func click(_ card: String, fromBottom: CGFloat = 60, count: Int = 1, from first: Int = 1, at time: TimeInterval = 0) async throws {
            try await waitForSettingsUI("the card \(card)", in: host.view) { frames.frames["preset-\(card)"] != nil }
            host.settle()
            let frame = try #require(frames.frames["preset-\(card)"])
            for click in first...max(first, count) {
                // A person's second click comes after the page has shown the first one.
                if click > first { try await pause() }
                try performNativeMouseClick(at: host.view.convert(CGPoint(x: frame.midX, y: frame.maxY - fromBottom), to: nil), in: host.window,
                                            clickCount: click, timestamp: time)
            }
            host.settle()
        }

        func key(_ characters: String, _ code: UInt16) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: host.window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code))
            try withNativeEventLoop { [host] in host.window.sendEvent(event) }
            host.settle()
        }

        /// The preset with the ring of the arrow keys.
        var marked: String? { presets.map(\.name).first { frames.frames["marked-\($0)"] != nil } }

        /// Lets the page show the last action before the next one: its layout, and its work on the main queue.
        func pause() async throws {
            for _ in 0..<3 { host.settle(); try await BetterTileClock.live.sleep(for: .milliseconds(5)) }
        }

        func type(_ text: String) throws {
            let editor = try #require(nameField?.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            host.settle()
        }

        /// The menu that a right click on the card shows.
        func menu(_ card: String, at x: CGFloat? = nil) throws -> NSMenu {
            let frame = try #require(frames.frames["preset-\(card)"])
            // The middle of the part that the line shows.
            let place = host.view.convert(CGPoint(x: frame.minX + (x ?? shown(card) / 2), y: frame.midY), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: place, modifierFlags: [], timestamp: 0,
                windowNumber: host.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            var view: NSView? = host.view.hitTest(place) ?? host.view
            while let next = view {
                if let menu = next.menu(for: event) { menu.update(); return menu }
                view = next.superview
            }
            return try #require(nil as NSMenu?)
        }

        func perform(_ title: String, on card: String) async throws {
            let menu = try menu(card)
            menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == title }))
            try await pause()
        }

        /// The part of the card that the line shows.
        func shown(_ card: String) -> CGFloat {
            guard let frame = frames.frames["preset-\(card)"], let add = frames.frames["preset-add"] else { return 0 }
            return min(frame.maxX, add.minX - LayoutWheelPresetCardMetrics.gap) - max(frame.minX, SettingsMetrics.rowInset)
        }

        var nameField: NSTextField? {
            func all(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(all) }
            return all(host.view).first { $0.isEditable }
        }
    }

    // MARK: Pictures

    private func pixels(_ image: NSImage) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 44, pixelsHigh: 44, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 176, bitsPerPixel: 32))
        bitmap.size = image.size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        let data = Data(bytes: try #require(bitmap.bitmapData), count: 176 * 44)
        #expect(data.contains { $0 != 0 })
        return data
    }

    // MARK: Cards

    @Test func aClickChoosesAndAnEditStaysInItsPreset() async throws {
        let stage = try Stage()
        defer { stage.close() }
        stage.model.updateConfiguration { $0.layoutWheel.innerSlots[0] = nil }
        try await stage.click("Balanced")
        #expect(stage.active == "Balanced" && stage.model.configuration.layoutWheel.levelCount == .two)
        let windows = stage.presets[0]
        #expect(stage.model.wheelContents(windows).innerSlots[0] == nil)
        // The name is a part of the card.
        try await stage.click("Windows", fromBottom: 14)
        #expect(stage.active == "Windows" && stage.model.configuration.layoutWheel.innerSlots[0] == nil)
    }

    @Test func aDoubleClickOnTheNameRenamesInPlace() async throws {
        let stage = try Stage()
        defer { stage.close() }
        try await stage.click("Balanced", fromBottom: 14, count: 2)
        try await waitForSettingsUI("the name field", in: stage.host.view) { stage.nameField?.currentEditor() != nil }
        try stage.type("Work")
        try stage.key("\r", 36)
        try await waitForSettingsUI("the end of the edit", in: stage.host.view) { stage.nameField == nil }
        #expect(stage.presets.map(\.name) == ["Windows", "Work", "Layouts & Desktops"])
        // The cards have the keys again.
        try await stage.pause()
        try stage.key("\u{F702}", 123)
        try await waitForSettingsUI("the mark", in: stage.host.view, timeout: .seconds(3)) { stage.marked == "Windows" }
        try stage.key("\r", 36)
        #expect(stage.active == "Windows")
        // Escape keeps the name, and a click on another card keeps what was typed.
        for (text, ends, name) in [("Other", "\u{1B}", "Work"), ("Home", nil, "Home"), (" ", "\r", "Home")] as [(String, String?, String)] {
            try await stage.click(stage.presets[1].name, fromBottom: 14, count: 2)
            try await waitForSettingsUI("the name field", in: stage.host.view) { stage.nameField?.currentEditor() != nil }
            try stage.type(text)
            if let ends { try stage.key(ends, ends == "\r" ? 36 : 53) } else { try await stage.click("Windows") }
            try await waitForSettingsUI("the end of the edit", in: stage.host.view) { stage.nameField == nil }
            #expect(stage.presets[1].name == name, "\(text)")
        }
    }

    @Test func addMakesAPresetAndAsksForItsName() async throws {
        let stage = try Stage()
        defer { stage.close() }
        try await stage.click("add")
        try await waitForSettingsUI("the name field", in: stage.host.view) { stage.nameField?.currentEditor() != nil }
        #expect(stage.presets.count == 4 && stage.active == "New Preset" && stage.model.configuration.layoutWheel.hasContents(of: .init()))
    }

    @Test func theArrowsMoveAndOnlyReturnOrSpaceChooses() async throws {
        let stage = try Stage(presets: 5)
        defer { stage.close() }
        // A click gives the cards the keys.
        try await stage.click("Windows")
        #expect(stage.marked == nil, "A click shows no mark.")
        for _ in 0..<2 { try stage.key("\u{F703}", 124) }
        #expect(stage.active == "Windows" && stage.marked == "Layouts & Desktops")
        try stage.key("\r", 36)
        #expect(stage.active == "Layouts & Desktops")
        try stage.key("\u{F702}", 123)
        try stage.key(" ", 49)
        #expect(stage.active == "Balanced" && stage.marked == "Balanced")
        try await stage.click("Windows")
        #expect(stage.marked == nil)
    }

    /// The actions of a card work on that card and leave the chosen one alone.
    @Test func actionsOnAnotherCardLeaveTheWheelAlone() throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        model.updateConfiguration { $0.layoutWheel.innerSlots[0] = .windowAction(.leftThird) }
        let wheel = model.configuration.layoutWheel, active = model.commandSettings.settings.activePreset
        let ids = LayoutWheelPreset.builtIns.map(\.id)
        #expect(model.changeWheelPresets { $0.duplicatePreset(ids[1]) } && model.changeWheelPresets { $0.renamePreset(ids[1], to: "Mine") })
        #expect(model.changeWheelPresets { $0.movePreset(ids[1], by: -1) } && model.changeWheelPresets { $0.resetPreset(ids[1]) })
        #expect(model.changeWheelPresets { $0.deletePreset(ids[2]) })
        #expect(model.commandSettings.settings.presets.map(\.name) == ["Mine", "Windows", "Balanced Copy"])
        #expect(model.configuration.layoutWheel == wheel && model.commandSettings.settings.activePreset == active)
    }

    @Test func aProblemWithTheFileLocksTheCards() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{ "version": 2 }"#.utf8).write(to: root.appendingPathComponent("Command Settings.json"))
        let model = makeOffscreenModel(store: .init(fileURL: root.appendingPathComponent("configuration.json")), system: FakeAppWindowSystem())
        try #require(model.commandSettingsProblem != nil)
        let stage = try Stage(model: model)
        defer { stage.close() }
        let presets = stage.presets
        try await stage.click("Balanced")
        try await stage.click("Balanced", fromBottom: 14, count: 2)
        try await stage.click("add")
        try await stage.pause()
        #expect(stage.presets == presets && stage.active == "Windows" && stage.nameField == nil)
        #expect(try stage.menu("Balanced").items.allSatisfy { $0.isSeparatorItem || !$0.isEnabled })
    }

    /// The question is recorded and answered here. It never becomes a window.
    /// Delete Preset is the first button of the question, and Cancel is the second.
    @Test(arguments: [false, true]) func deleteAsksFirst(confirms: Bool) async throws {
        let stage = try Stage()
        defer { stage.close() }
        try await stage.click("Balanced")
        let questions = try AlertRecorder.answering(confirms ? .alertFirstButtonReturn : .alertSecondButtonReturn) {
            if confirms {
                let menu = try stage.menu("Balanced")
                menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == "Delete Preset…" }))
            } else {
                try stage.key("\u{7F}", 51)
            }
            for _ in 0..<5 { stage.host.settle() }
        }
        #expect(questions == ["Delete “Balanced”?"] && stage.presets.count == 3)
        // The answer comes on the main queue, after this.
        #expect(await waitFor { AlertRecorder.answers == 1 })
        try await stage.pause()
        #expect(stage.presets.map(\.name) == (confirms ? ["Windows", "Layouts & Desktops"] : ["Windows", "Balanced", "Layouts & Desktops"]))
    }

}

/// Answers a SwiftUI alert in place of the user, before AppKit makes a window of it.
@MainActor private enum AlertRecorder {
    /// The answers that the last `answering` gave.
    private(set) static var answers = 0

    static func answering(_ answer: NSApplication.ModalResponse, _ body: () throws -> Void) throws -> [String] {
        var questions: [String] = []
        answers = 0
        let ask: @convention(block) (NSAlert, NSWindow, (@convention(block) (Int) -> Void)?) -> Void = { alert, _, done in
            questions.append(alert.messageText)
            DispatchQueue.main.async {
                done?(answer.rawValue)
                answers += 1
            }
        }
        let block: @convention(block) (NSWindow, NSWindow, (@convention(block) (Int) -> Void)?) -> Void = { _, sheet, done in
            Issue.record("A sheet would show: \(sheet)")
            done?(NSApplication.ModalResponse.cancel.rawValue)
        }
        let alert = try #require(class_getInstanceMethod(NSAlert.self, #selector(NSAlert.beginSheetModal(for:completionHandler:))))
        let sheet = try #require(class_getInstanceMethod(NSWindow.self, #selector(NSWindow.beginSheet(_:completionHandler:))))
        let oldAlert = method_setImplementation(alert, imp_implementationWithBlock(ask))
        let oldSheet = method_setImplementation(sheet, imp_implementationWithBlock(block))
        defer {
            method_setImplementation(alert, oldAlert)
            method_setImplementation(sheet, oldSheet)
        }
        try body()
        return questions
    }
}
