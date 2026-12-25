// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import BetterTileTestSupport
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct SettingsWindowHolderTests {
    /// Calls the holder as the app delegate does.
    @MainActor private final class Closer: NSObject, NSWindowDelegate {
        var screens = [NSRect(x: 1_000_000, y: 0, width: 10_000, height: 2_000)]
        var layouts = FileManager.default.temporaryDirectory.appending(path: "HolderLayouts-" + UUID().uuidString)
        var pipelineReleases = 0
        let clock = ManualClock()
        lazy var holder = SettingsWindowHolder(
            screens: { [weak self] in self?.screens ?? [] }, idle: IdleRelease(clock: clock.clock, isBusy: { false }),
            makeDrafts: { [layouts] in .init(layout: SavedLayoutEditor(files: .init(directory: layouts))) },
            releasePipeline: { [weak self] in self?.pipelineReleases += 1 })
        func windowWillClose(_ notification: Notification) {
            guard notification.object as? NSWindow === holder.window else { return }
            holder.windowWillClose()
        }
    }

    private let closer = Closer()
    private var holder: SettingsWindowHolder { closer.holder }

    /// Lets the minute after a close go by, and waits until the window is gone.
    private func rest() async {
        let before = closer.pipelineReleases
        await closer.clock.waitForSleepers(count: 1)
        closer.clock.advance(by: .seconds(60))
        #expect(await waitFor { closer.pipelineReleases == before + 1 })
        #expect(holder.window == nil)
    }

    /// Settings as the app delegate builds it.
    private func showSettings(_ model: BetterTileModel, page: SettingsDestination = .general) -> NSWindow {
        holder.show(present: { window, _ in window.orderFrontRegardless() }, make: { drafts in
            window(SettingsTestFactory.makeSettingsView(
                model: model, openSetup: {}, selection: page, layoutEditor: drafts.layout,
                workspaceEditor: drafts.workspace))
        })
        return holder.window!
    }

    private func window(_ view: some View) -> NSWindow {
        let window = SettingsWindowChrome.makeSettingsWindow(
            host: NSHostingController(rootView: view), title: "Holder",
            frameAutosaveName: "BetterTileHolderTest") {
            OffscreenTestWindow(contentRect: $0, styleMask: $1, backing: .buffered, defer: true)
        }
        window.delegate = closer
        return window
    }

    init() { UserDefaults.standard.removeObject(forKey: "NSWindow Frame BetterTileHolderTest") }

    @discardableResult
    private func show(_ view: (SettingsWindowHolder.Drafts) -> some View, created: @escaping (Bool) -> Void = { _ in }) -> NSWindow {
        holder.show(present: { window, isNew in created(isNew); window.orderFrontRegardless() }, make: { drafts in window(view(drafts)) })
        return holder.window!
    }

    @Test(arguments: SettingsDestination.allCases)
    func aClosedWindowFreesItsPageAndEditors(page: SettingsDestination) async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        weak var window: NSWindow?
        weak var host: NSViewController?
        weak var content: NSView?
        weak var editor: SavedLayoutEditor?
        try autoreleasepool {
            let shown = showSettings(model, page: page)
            turnNativeRunLoop(each: 0.01, layout: try #require(shown.contentView))
            window = shown; host = shown.contentViewController; content = shown.contentView
            editor = holder.drafts?.layout
            #expect(editor != nil)
            shown.close()
        }
        await rest()
        #expect(await waitFor { host == nil && content == nil && editor == nil },
                "host \(host != nil), content \(content != nil), editor \(editor != nil)")
        // macOS 26 can keep the empty window.
        if #available(macOS 27, *) { #expect(await waitFor { window == nil }) }
    }

    @Test func aClosedWindowComesBackWithinAMinuteAsItWas() async throws {
        var isNew: [Bool] = [], left = 0
        let first = show({ _ in Text("first").onDisappear { left += 1 } }, created: { isNew.append($0) })
        first.setContentSize(NSSize(width: 1200, height: 830))
        let frame = first.frame
        first.close()
        await closer.clock.waitForSleepers(count: 1)
        closer.clock.advance(by: .seconds(60) - .milliseconds(1))
        // A wait that had ended would free the page in these turns.
        for _ in 0..<50 { await Task.yield() }
        turnNativeRunLoop(each: 0.01)
        #expect(show({ _ in Text("second") }, created: { isNew.append($0) }) === first)
        #expect(first.isVisible && first.frame == frame && first.delegate === closer)
        // The end of the first minute means nothing to a window that is open again.
        closer.clock.advance(by: .seconds(120))
        for _ in 0..<50 { await Task.yield() }
        turnNativeRunLoop(each: 0.01)
        #expect(holder.window === first && first.contentViewController != nil && left == 0 && closer.pipelineReleases == 0)
        #expect(isNew == [true, false])
        first.close()
        await rest()
    }

    @Test func settingsThatOpenLaterGetANewWindowInTheSamePlace() async throws {
        var isNew: [Bool] = []
        let first = show({ _ in Text("first") }, created: { isNew.append($0) })
        first.setContentSize(NSSize(width: 1200, height: 830))
        let frame = first.frame
        first.close()
        await rest()
        let second = show({ _ in Text("second") }, created: { isNew.append($0) })
        #expect(second !== first)
        #expect(second.frame == frame, "\(second.frame) after \(frame)")
        #expect(second.frameAutosaveName == "BetterTileHolderTest")
        #expect(isNew == [true, false], "Only the first window of a launch is centred")
        show { _ in Text("third") }
        #expect(holder.window === second, "An open window only comes to the front")
        second.close()
        await rest()
    }

    @Test(arguments: [true, false]) func aPlaceOnADisplayThatIsGoneIsNotUsedAgain(reopensAtOnce: Bool) async {
        var isNew: [Bool] = []
        show({ _ in Text("first") }, created: { isNew.append($0) }).close()
        if !reopensAtOnce { await rest() }
        closer.screens = []
        let second = show({ _ in Text("second") }, created: { isNew.append($0) })
        #expect(isNew == [true, true], "The window is centred again")
        show({ _ in Text("third") }, created: { isNew.append($0) })
        #expect(isNew == [true, true, false], "An open window stays where it is")
        second.close()
        await rest()
    }

    /// The window needs a part of its title bar on a screen, or nobody can move it back.
    @Test(arguments: [(0, 0, true), (-1100, 0, true), (-1160, 0, false), (0, 100, true), (0, 830, false), (0, -500, true), (0, -900, false)])
    func aPlaceNeedsATitleBarThatCanBeReached(dx: Double, dy: Double, isKept: Bool) async {
        var isNew: [Bool] = []
        let first = show({ _ in Text("first").frame(minWidth: 980, minHeight: 640) }, created: { isNew.append($0) })
        first.setContentSize(NSSize(width: 1200, height: 830))
        // The screen starts where the window is, moved by dx and dy.
        closer.screens = [NSRect(x: first.frame.minX - dx, y: first.frame.minY - dy, width: 1600, height: 1000)]
        first.close()
        await rest()
        let second = show({ _ in Text("second") }, created: { isNew.append($0) })
        #expect(isNew == [true, !isKept])
        second.close()
        await rest()
    }

    /// A menu row can ask for another page while the closed window waits.
    @Test(arguments: [true, false]) func aRequestedPageOpensAfterAClose(reopensAtOnce: Bool) async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        func sidebar(_ view: NSView) -> NSTableView? { view as? NSTableView ?? view.subviews.lazy.compactMap(sidebar).first }
        func row(_ window: NSWindow) -> Int? { window.contentView.flatMap(sidebar)?.selectedRow }
        // The row that Snap Zones has when it is the first page.
        let example = showSettings(model, page: .snapZones)
        #expect(await waitFor { row(example) ?? -1 >= 0 })
        let snapZones = row(example)
        example.close()
        await rest()

        let first = showSettings(model)
        #expect(await waitFor { row(first) ?? -1 >= 0 })
        #expect(row(first) != snapZones)
        first.close()
        if !reopensAtOnce { await rest() }
        model.requestedSettingsDestination = .snapZones
        let second = showSettings(model)
        #expect((second === first) == reopensAtOnce)
        #expect(await waitFor { model.requestedSettingsDestination == nil && row(second) == snapZones },
                "row \(row(second) ?? -1)")
        second.close()
        await rest()
    }

    /// The user types a number and closes the window at once.
    @Test(arguments: [("7", false), ("11", false), ("7", true)])
    func aNumberTypedInTheLayoutEditorStaysAsADraft(shown: String, reopensAtOnce: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: closer.layouts) }
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let slots = [SavedLayoutSlot(id: "a", bundleID: "com.apple.Safari"), SavedLayoutSlot(id: "b", bundleID: "com.apple.Notes")]
        let isManual = shown == "11"
        let saved = isManual
            ? SavedLayoutDocument(name: "Test", mode: .manual, slots: [slots[0]], windows: [
                .init(slot: "a", rect: .init(x: 0.11, y: 0.13, width: 0.43, height: 0.53))])
            : SavedLayoutDocument(name: "Test", mode: .bento, layout: .split(axis: .vertical, ratios: [0.37, 0.63], children: [.slot("a"), .slot("b")]),
                                  slots: slots, paneGap: 7)
        let writer = SavedLayoutEditor(files: .init(directory: closer.layouts))
        writer.newLayout()
        #expect(writer.edit { $0 = saved } && writer.save())

        let window = showSettings(model, page: .savedLayouts)
        window.setContentSize(NSSize(width: 1100, height: 900))
        let content = try #require(window.contentView)
        let editor = try #require(holder.drafts?.layout)
        #expect(await waitFor { content.layoutSubtreeIfNeeded(); return editor.document != nil })
        turnNativeRunLoop(each: 0.01, layout: content)
        func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? view.subviews.flatMap(fields) }
        // Edit Layout is the first button over the first switch of the page.
        func switches(_ view: NSView) -> [NSSwitch] { (view as? NSSwitch).map { [$0] } ?? view.subviews.flatMap(switches) }
        let highest = try #require(switches(content).map { $0.convert($0.bounds, to: nil) }.max { $0.maxY < $1.maxY })
        var point = NSPoint(x: highest.midX, y: highest.maxY)
        if isManual { editor.selectedRectangle = "a" } else { editor.selectedPane = "0" }
        func field() -> NSTextField? { fields(content).first { $0.stringValue == shown } }
        while field() == nil, point.y < 800 {
            point.y += 8
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: Double(point.y),
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                try withNativeEventLoop { window.sendEvent(event) }
            }
            turnNativeRunLoop(2, each: 0.005, layout: content)
        }
        #expect(window.makeFirstResponder(try #require(field(), "\(fields(content).map(\.stringValue))")))
        let text = try #require(window.firstResponder as? NSTextView)
        text.selectAll(nil)
        text.insertText("12", replacementRange: text.selectedRange())
        turnNativeRunLoop(each: 0.01, layout: content)
        #expect(!editor.hasUnsavedChanges)
        weak let closed = window
        window.close()
        if !reopensAtOnce { await rest() }
        let next = showSettings(model, page: .savedLayouts)
        #expect((next === closed) == reopensAtOnce && holder.drafts?.layout === editor)
        #expect(await waitFor { editor.hasUnsavedChanges })
        let document = try #require(editor.document)
        if case let .split(_, ratios, _)? = document.layout {
            #expect(document.paneGap == 12 && ratios == [0.37, 0.63], "\(document.paneGap) \(ratios)")
        } else {
            let rect = try #require(document.windows.first).rect
            #expect([rect.x, rect.y, rect.width, rect.height].contains { abs($0 - 0.12) < 0.0001 }, "\(rect)")
        }
        next.close()
        await rest()
    }

    @Test func anUnsavedWorkspaceDraftSurvivesTheWindow() async throws {
        let window = show { _ in Text("page") }
        let drafts = try #require(holder.drafts)
        drafts.workspace.draft = WorkspaceContinuitySettings(
            desktop: .init(displayID: DisplayID(rawValue: "d"), spaceID: NativeSpaceID(rawValue: 1)), entry: nil,
            navigation: nil, position: nil, originalPosition: nil, saved: false, following: false, paused: false, otherNames: [])
        drafts.workspace.draft?.name = "Writing"
        #expect(drafts.areUnsaved)
        window.close()
        await rest()
        #expect(holder.drafts?.workspace === drafts.workspace)
        let next = show { _ in Text("page") }
        #expect(holder.drafts?.workspace === drafts.workspace)
        drafts.workspace.draft = nil
        next.close()
        await rest()
        #expect(holder.drafts == nil)
    }

}
