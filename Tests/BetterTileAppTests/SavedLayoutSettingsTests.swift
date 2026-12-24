import AppKit
import BetterTileCore
import BetterTileTestSupport
import SwiftUI
import Testing
@testable import BetterTileApp

/// Hosts the Saved Layouts page on its own, not inside the Settings shell, so changes to the shell's
/// header or padding cannot move the canvas. Tests find the stage through `SavedLayoutStageAnchorView`.
@MainActor private final class SavedLayoutUIHarness {
    final class PaletteState { var loaded = false }
    let paletteState = PaletteState()
    let paletteClock = ManualClock()
    final class InputClock {
        var time: TimeInterval = 1000
        var now: Date { Date(timeIntervalSince1970: time) }
    }
    let inputClock = InputClock()
    static let size = NSSize(width: 760, height: 1300)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SavedLayoutUI-" + UUID().uuidString)
    let editor: SavedLayoutEditor
    let model: BetterTileModel
    let window: NSWindow
    let host: NSHostingView<AnyView>
    weak var foundAnchor: SavedLayoutStageAnchorView?

    init(state: String = "populated", appearance: NSAppearance.Name = .aqua,
         badgeActivated: (() -> Void)? = nil, chooser: Bool = false, paletteDelay: Duration = .zero) throws {
        _ = NSApplication.shared
        editor = SavedLayoutEditor(files: .init(directory: directory.appendingPathComponent("layouts")))
        model = makeOffscreenModel(store: .init(fileURL: directory.appendingPathComponent("configuration.json")),
                                system: FakeAppWindowSystem(), startRuntime: false)
        model.hasAccessibilityPermission = false
        if state != "empty" {
            editor.newLayout()
            #expect(editor.edit { document in
                document = SavedLayoutDocument(name: "Writing", mode: .bento,
                    layout: .split(axis: .vertical, ratios: [0.63, 0.37], children: [.slot("editor"),
                        .split(axis: .horizontal, ratios: [0.5, 0.5], children: [.slot("browser"), .empty])]),
                    slots: [.init(id: "editor", bundleID: "com.apple.dt.Xcode"), .init(id: "browser", bundleID: "com.apple.Safari")], paneGap: 6)
            })
            editor.selectedPane = "0"
        }
        if state == "long" {
            #expect(editor.edit {
                $0.name = "Research, writing, and review for the autumn product launch across the international team"
                $0.slots[0].prefer = [.app("org.example.International-Research-Workspace-Experimental-Edition-2026")]
            })
        }
        if state == "tabbed" {
            editor.setMode(.tabbed)
            let document = try #require(editor.document)
            let pane = try #require(SavedLayoutCanvasGeometry.panes(document).first)
            editor.assign(bundleID: "com.apple.Notes", pane: pane)
            editor.selectedPane = pane.id
        }
        if state == "manual" {
            editor.setMode(.manual)
            editor.selectedRectangle = "editor"
        }
        if state == "invalid" {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let bad = directory.appendingPathComponent("invalid.json")
            try Data("{\"version\":2,\"name\":\"Invalid\",\"mode\":\"bento\",\"slots\":[],\"layout\":{\"slot\":\"unknown\"}}".utf8).write(to: bad)
            #expect(!editor.load(bad, importing: true))
        }
        if ["narrow", "small", "short"].contains(state) {
            #expect(editor.edit {
                $0.layout = .split(axis: state == "short" ? .horizontal : .vertical,
                    ratios: state == "narrow" ? [0.01, 0.99] : [0.15, 0.85], children: [.slot("editor"), .slot("browser")])
                $0.paneGap = 0
            })
        }
        if state == "float" {
            #expect(editor.edit {
                $0.slots.append(.init(id: "notes", bundleID: "com.apple.Notes"))
                $0.floats = [.init(slot: "notes", rect: .init(x: 0.65, y: 0.05, width: 0.15, height: 0.6))]
            })
            editor.selectedPane = nil
            editor.selectedRectangle = "notes"
        }
        let apps = [ApplicationChoice(bundleIdentifier: "com.apple.Safari", name: "Safari", url: URL(filePath: "/Applications/Safari.app")),
                    ApplicationChoice(bundleIdentifier: "com.apple.Notes", name: "Notes", url: URL(filePath: "/System/Applications/Notes.app"))]
        let paletteState = self.paletteState
        let paletteClock = self.paletteClock
        let palette = SavedLayoutPaletteSource(installed: {
            if paletteDelay > .zero { try? await paletteClock.sleep(for: paletteDelay) }
            paletteState.loaded = true
            return apps
        }, running: { [] },
                                               recent: RecentApplications(defaults: MemoryDefaults()))
        let inputClock = self.inputClock
        let interaction = CanvasInteractionSource(keys: .init(secondsSinceKeyDown: { .infinity }), now: { inputClock.now })
        editor.clock = { inputClock.time }
        let content: AnyView
        if let badgeActivated {
            content = AnyView(SavedLayoutCanvasView(editor: editor, document: try #require(editor.document),
                staging: .init(hoveredPane: "0"), paletteSource: palette,
                paneBadge: { $0.id == "0" ? .init(text: "Choose window", tone: .warning, chooses: true) : nil },
                badgeChooser: { _ in chooser ? AnyView(Text("Fixture window choice").onAppear(perform: badgeActivated)) : nil },
                badgeAction: { _ in chooser ? nil : badgeActivated }, interaction: interaction))
        } else {
            content = AnyView(SavedLayoutSettings(editor: editor, model: model, displayTriggers: nil,
                                                paletteSource: palette, canvasInteraction: interaction, editing: true))
        }
        host = NSHostingView(rootView: AnyView(content.environment(\.accessibilityEnabled, true)
            .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light)))
        window = OffscreenTestWindow(contentRect: NSRect(origin: NSPoint(x: 12000, y: 0), size: Self.size),
                         styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        host.appearance = window.appearance
        window.contentView = host
        window.setContentSize(Self.size)
        window.acceptsMouseMovedEvents = true
        window.makeFirstResponder(host)
    }

    func settle(ordered: Bool = false) async throws {
        var previousFrame: CGRect?
        // The first condition that blocked the last poll, so a failed settle says what never arrived.
        var blocked = "no poll ran"
        func block(_ reason: String) -> Bool { blocked = reason; previousFrame = nil; return false }
        do {
            try await waitForSettingsUI("the current canvas revision and stable stage geometry", in: host) {
                guard editor.document != nil else {
                    blocked = "host size \(host.bounds.size)"
                    return host.bounds.size == Self.size
                }
                guard let anchor = stageAnchor() else { return block("no stage anchor") }
                guard let presentation = anchor.presentation else { return block("no stage presentation") }
                guard presentation.document == editor.displayDocument else { return block("an older canvas document") }
                guard presentation.selectedPane == editor.selectedPane,
                      presentation.selectedRectangle == editor.selectedRectangle else {
                    return block("selection \(String(describing: presentation.selectedPane)), "
                        + "\(String(describing: presentation.selectedRectangle)) instead of "
                        + "\(String(describing: editor.selectedPane)), \(String(describing: editor.selectedRectangle))")
                }
                guard presentation.applicationsResolved else { return block("page applications not resolved") }
                guard paletteState.loaded else { return block("palette not loaded") }
                guard presentation.installedIDs == ["com.apple.Safari", "com.apple.Notes"] else {
                    return block("installed apps \(presentation.installedIDs)")
                }
                // AppKit rounds the anchor view to whole backing pixels; SwiftUI keeps fractional geometry.
                // At 1x a 299.375-point stage has a 299-point anchor, so allow up to one backing pixel.
                let pixel = 1 / max(window.backingScaleFactor, 1)
                guard abs(presentation.stageFrame.width - anchor.bounds.width) <= pixel,
                      abs(presentation.stageFrame.height - anchor.bounds.height) <= pixel else {
                    return block("stage frame \(presentation.stageFrame.size) and anchor \(anchor.bounds.size) differ")
                }
                let frame = host.convert(anchor.bounds, from: anchor)
                guard frame.width > 300, frame.height > 150 else { return block("stage \(frame.size) too small") }
                defer { previousFrame = frame }
                blocked = previousFrame == nil ? "first stable-geometry sample \(frame)"
                    : "stage moved from \(previousFrame!) to \(frame)"
                return previousFrame == frame
            }
        } catch {
            Issue.record("The Saved Layouts page did not settle; the last poll was blocked by: \(blocked)")
            throw error
        }
        #expect(window.isVisible == ordered)
        #expect(!window.isKeyWindow, Comment(rawValue: keyWindowDiagnostics(window)))
        #expect(host.bounds.size == Self.size)
    }

    func nodes() -> [(object: NSObject, label: String, role: String)] {
        func attribute(_ object: NSObject, _ selector: Selector) -> Any? {
            guard object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue()
        }
        var seen: Set<ObjectIdentifier> = []
        func walk(_ element: Any) -> [(NSObject, String, String)] {
            guard let object = element as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return [] }
            let labels = [#selector(NSAccessibilityProtocol.accessibilityLabel),
                          #selector(NSAccessibilityProtocol.accessibilityTitle),
                          #selector(NSAccessibilityProtocol.accessibilityValue)].compactMap { attribute(object, $0) as? String }
            let label = labels.first { !$0.isEmpty } ?? ""
            let role = attribute(object, #selector(NSAccessibilityProtocol.accessibilityRole)) as? String ?? ""
            let children = attribute(object, #selector(NSAccessibilityProtocol.accessibilityChildren)) as? [Any]
                ?? legacyAccessibilityChildren(of: object) as? [Any] ?? []
            let contents = attribute(object, #selector(NSAccessibilityProtocol.accessibilityContents)) as? [Any] ?? []
            let navigation = attribute(object, #selector(NSAccessibilityProtocol.accessibilityChildrenInNavigationOrder)) as? [Any] ?? []
            return [(object, label, role)] + (children + contents + navigation).flatMap(walk)
        }
        return walk(host)
    }

    func capture(_ url: URL) throws {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        window.appearance?.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: bitmap) }
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }

    func close() {
        model.shutdown(); window.close()
        try? FileManager.default.removeItem(at: directory)
    }
}

extension SavedLayoutUIHarness {
    /// Keeps the anchor found last while it is still in the page, so settling polls do not search the whole view
    /// tree every time. A replaced anchor leaves the page, and the next call finds the new one.
    fileprivate func stageAnchor() -> SavedLayoutStageAnchorView? {
        if let anchor = foundAnchor, anchor.isDescendant(of: host) { return anchor }
        func find(_ view: NSView) -> SavedLayoutStageAnchorView? {
            if let anchor = view as? SavedLayoutStageAnchorView { return anchor }
            return view.subviews.lazy.compactMap(find).first
        }
        foundAnchor = find(host)
        return foundAnchor
    }

    /// The canvas stage in host coordinates (top-left origin), read from the stage's AppKit anchor view.
    fileprivate func stage() throws -> CGRect {
        let anchor = try #require(stageAnchor())
        let frame = host.convert(anchor.bounds, from: anchor)
        #expect(host.isFlipped)
        #expect(frame.width > 300 && frame.height > 150)
        return frame
    }
}

@Test(.appTestApplication, .settingsUI) @MainActor func savedLayoutSettingsCommandSSavesAnExistingDraftOffscreen() async throws {
    let harness = try SavedLayoutUIHarness()
    defer { harness.close() }
    #expect(harness.editor.save(as: "Before"))
    #expect(harness.editor.edit { $0.name = "Keyboard save" })
    try await harness.settle()
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 1000, windowNumber: harness.window.windowNumber,
        context: nil, characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
    #expect(try withNativeEventLoop { harness.window.performKeyEquivalent(with: event) })
    try await harness.settle()
    #expect(!harness.editor.isDirty)
    let file = try #require(harness.editor.url)
    #expect(try SavedLayoutValidator.decode(harness.editor.files.read(file)).name == "Keyboard save")
}

/// Dispatch through the production SwiftUI buttons, never AXPress or editor selection actions.
/// An unordered hidden host does not dispatch pointer events on this SDK.
@Suite(.appTestApplication, .serialized, .settingsUI) @MainActor struct SavedLayoutCanvasHitTests {

    private func click(_ point: CGPoint, in harness: SavedLayoutUIHarness) async throws {
        // Every call is a separate single click. Fast condition-based waits must not turn two
        // divider probes into an accidental double-click that equalizes the layout.
        harness.inputClock.time += NSEvent.doubleClickInterval + 1
        let location = harness.host.convert(point, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: harness.inputClock.time, windowNumber: harness.window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            try withNativeEventLoop { harness.window.sendEvent(event) }
        }
        try await harness.settle(ordered: true)
    }

    // The host is offscreen, so seed hover; dispatch real pointer clicks through the production buttons.
    /// The chooser=true case is local-only: AppKit constrains SwiftUI's native
    /// popover onto a connected screen even with an offscreen anchor window.
    @Test(arguments: OffscreenTestWindows.localWindowTestsEnabled ? [false, true] : [false])
    func hoveredRemoveAndChoosingBadgeHaveSeparatePointerTargets(chooser: Bool) async throws {
        var badgeClicks = 0
        let harness = try SavedLayoutUIHarness(badgeActivated: { badgeClicks += 1 }, chooser: chooser)
        defer { harness.close() }
        let initial = try #require(harness.editor.document)
        #expect(initial.mode == .bento && initial.groups.isEmpty && initial.floats.isEmpty)
        #expect(try SavedLayoutCanvas.node(at: [0], in: #require(initial.layout)) == .slot("editor"))
        harness.window.orderFront(nil)
        try await harness.settle(ordered: true)
        let stage = try harness.stage()
        let right = stage.minX + stage.width * 0.63 - 3
        let remove = CGPoint(x: right - SettingsSpacing.s1 - SettingsSpacing.s6 / 2,
                             y: stage.minY + 3 + SettingsSpacing.s1 + SettingsSpacing.s6 / 2)
        let badge = CGPoint(x: right - 6 - SettingsSpacing.s8 - 50, y: stage.minY + 3 + 6 + 10)
        try await click(badge, in: harness)
        try await waitForSettingsUI("the badge action or chooser", in: harness.host) { badgeClicks == 1 }
        #expect(badgeClicks == 1)
        #expect(harness.editor.document?.slots.contains { $0.id == "editor" } == true)
        // Close the popover before testing the adjacent Remove target.
        if chooser { harness.window.endEditing(for: nil); try await click(CGPoint(x: stage.minX + 20, y: stage.maxY - 20), in: harness) }
        try await click(remove, in: harness)
        #expect(harness.editor.document?.slots.first { $0.id == "editor" }?.prefer == [])
        #expect(harness.editor.document?.slots.contains { $0.id == "browser" } == true)
        #expect(badgeClicks == 1)
    }

    @Test func draggingSecondaryTabbedChipMovesItsWholePane() async throws {
        let harness = try SavedLayoutUIHarness(state: "tabbed")
        defer { harness.close() }
        harness.window.orderFront(nil)
        try await harness.settle(ordered: true)
        let document = try #require(harness.editor.document)
        let layout = try #require(document.layout)
        let leaves = SavedLayoutCanvas.leaves(layout, paneGap: document.paneGap)
        let source = try #require(leaves.first)
        let destination = try #require(leaves.last)
        let stage = try harness.stage()
        // Two content-sized stacks: the secondary icon is to the right of the pane centre.
        let start = CGPoint(x: stage.minX + stage.width * (source.rect.x + source.rect.width / 2) + 40,
                            y: stage.minY + stage.height * (source.rect.y + source.rect.height / 2) - 10)
        let end = CGPoint(x: stage.minX + stage.width * (destination.rect.x + destination.rect.width / 2),
                          y: stage.minY + stage.height * (destination.rect.y + destination.rect.height / 2))
        func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
            let event = try #require(NSEvent.mouseEvent(with: type, location: harness.host.convert(point, to: nil),
                modifierFlags: [], timestamp: harness.inputClock.time, windowNumber: harness.window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            try withNativeEventLoop { harness.window.sendEvent(event) }
        }
        try send(.leftMouseDown, start)
        for step in 1...12 {
            let fraction = Double(step) / 12
            let point = CGPoint(x: start.x + (end.x - start.x) * fraction,
                                y: start.y + (end.y - start.y) * fraction)
            harness.inputClock.time += 0.02
            try send(.leftMouseDragged, point)
            try await waitForSettingsUI("drag sample \(step)", in: harness.host) {
                guard let drag = harness.stageAnchor()?.presentation?.dragPoint else { return false }
                return abs(drag.x - (point.x - stage.minX)) < 1 && abs(drag.y - (point.y - stage.minY)) < 1
            }
        }
        try send(.leftMouseUp, end)
        try await harness.settle(ordered: true)
        let updated = try #require(harness.editor.document?.layout)
        let moved = SavedLayoutCanvas.leaves(updated, paneGap: document.paneGap)
        #expect(moved.first?.node == destination.node)
        #expect(moved.last?.node == source.node)
        #expect(harness.editor.document?.slots == document.slots)
    }

}
