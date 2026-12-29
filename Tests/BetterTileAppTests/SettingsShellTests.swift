import AppKit
import Carbon
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

/// Behaviour of the Settings shell: search, its results in the sidebar, page requests and ⌘F.
/// Each test drives the real window content through AppKit, as a person would.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct SettingsShellTests {
    // Sidebar rows with an empty query: section headers count as rows.
    // General starts at 1. Window Management starts at 4. Switching & Dock starts at 12.
    private static let unfilteredRowCount = 4 + SettingsDestination.allCases.count

    /// Also when the page shown before has results of its own.
    @Test(arguments: [(SettingsDestination.windowLayout, "dark mode", SettingsDestination.general), (.general, "hide icon", .menuBar)])
    func thePageIsThatOfTheSelectedResult(start: SettingsDestination, text: String, end: SettingsDestination) async throws {
        let shell = try ShellWindow(selection: start)
        defer { shell.close() }
        try await shell.waitFor("the \(start.rawValue) page") { shell.pageSubtitleIsShown(start) }
        try shell.type(text)
        try await shell.waitFor("\(end.rawValue) for “\(text)”") {
            shell.resultPages.isSuperset(of: [start, end]) && shell.search?.selection?.page == end
                && shell.pageSubtitleIsShown(end) && !shell.pageSubtitleIsShown(start)
        }
        // The control of the result shows and is marked, not another one with a match.
        try await shell.waitFor("the marked result") {
            guard let search = shell.search, let key = search.selection else { return false }
            return search.landing?.key == key && search.isShown(key) && search.mark(for: key) == .match
        }
    }

    @Test func aQueryWithNoMatchKeepsThePageForWhenItClears() async throws {
        let shell = try ShellWindow(selection: .shortcuts)
        defer { shell.close() }
        try await shell.waitFor("the Shortcuts page") { shell.switchCount == 1 }
        // “z” still finds something, so the page list leaves and comes back while the person types.
        for text in ["z", "zz", "zzqx"] {
            try shell.type(text)
            try await shell.waitFor("the sidebar for “\(text)”") {
                (shell.sidebarRows == nil) == (text == "z") && shell.findBox?.stringValue == text
            }
        }
        try await shell.waitFor("the empty state beside every page") {
            shell.element(labelled: "Clear Search") != nil && shell.switchCount == 0
                && shell.sidebarRows == Self.unfilteredRowCount && shell.findBox?.stringValue == "zzqx"
        }
        try shell.type("")
        try await shell.waitFor("the Shortcuts page again") {
            shell.switchCount == 1 && shell.sidebarRows == Self.unfilteredRowCount && shell.selectedSidebarRow == 7
        }
    }

    /// Up and Down move through the results while the field keeps the keyboard, and Return opens one.
    @Test func arrowsAndReturnOpenAResult() async throws {
        let shell = try ShellWindow(selection: .general)
        defer { shell.close() }
        try await shell.waitFor("the search field") { shell.findBox != nil && shell.search != nil }
        try shell.type("gap")
        let search = try #require(shell.search)
        try await shell.waitFor("results for “gap”") { search.visibleOrder.count > 1 && shell.pageSubtitleIsShown(.windowLayout) }
        let order = search.visibleOrder
        #expect(search.selection?.title == "Pane gap")
        let first = try #require(search.selection.flatMap(order.firstIndex))
        try shell.press(.down)
        try await shell.waitFor("the next result") { search.selection == order[min(first + 1, order.count - 1)] }
        #expect(shell.findBoxIsFocused)
        try shell.press(.up)
        try await shell.waitFor("the first result again") { search.selection == order[first] }
        try shell.press(.enter)
        try await shell.waitFor("the opened result") {
            search.landing?.key == order[first] && search.landing?.isChosen == true
        }
        #expect(shell.findBox?.stringValue == "gap" && search.keepsReveals)
    }

    @Test(arguments: ClearPath.allCases)
    func everyClearPathEmptiesTheQuery(path: ClearPath) async throws {
        let shell = try ShellWindow(selection: .general)
        defer { shell.close() }
        try await shell.waitFor("the unfiltered sidebar and search field") {
            shell.sidebarRows == Self.unfilteredRowCount && shell.findBox != nil
        }
        try shell.type(path == .detailButton ? "zzqx" : "keyboard")
        try await shell.waitFor("the searched sidebar") { shell.search?.isBlank == false }
        switch path {
        case .detailButton:
            try await shell.waitFor("the Clear Search button") { shell.element(labelled: "Clear Search") != nil }
            #expect(AXProbe.press(try #require(shell.element(labelled: "Clear Search"))))
        case .fieldButton:
            try await shell.waitFor("the clear button") { shell.element(labelled: "Clear search") != nil }
            #expect(AXProbe.press(try #require(shell.element(labelled: "Clear search"))))
        case .escape:
            let editor = try #require(shell.findBox?.currentEditor() as? NSTextView)
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        }
        try await shell.waitFor("the cleared query") {
            shell.findBox?.stringValue == "" && shell.sidebarRows == Self.unfilteredRowCount
        }
    }

    enum ClearPath: CaseIterable { case detailButton, fieldButton, escape }

    @Test(arguments: [KeyPress.latinF, .russianF])
    func commandFFocusesTheSearchField(press: KeyPress) async throws {
        let shell = try ShellWindow(selection: .shortcuts)
        defer { shell.close() }
        try await shell.waitFor("the Shortcuts page") { shell.switchCount == 1 }
        let outline = try #require(shell.outline)
        shell.window.makeFirstResponder(outline)
        #expect(!shell.findBoxIsFocused)
        let event = try press.event(windowNumber: shell.window.windowNumber)
        #expect(shell.window.performKeyEquivalent(with: event))
        try await shell.waitFor("the focused search field") { shell.findBoxIsFocused }
    }

    /// The find shortcut follows the layout's Command-key character, as macOS menu shortcuts do.
    @Test(arguments: KeyPress.allCases)
    func theFindShortcutMatchesTheCommandLayerCharacter(press: KeyPress) throws {
        let event = try press.event()
        #expect(FindShortcutCatcher.isFindShortcut(event) == press.isFind)
        // The layouts really differ from the Latin letters the shortcut is named after.
        switch press {
        case .russianF, .greekF, .dvorakCommandF: #expect(event.charactersIgnoringModifiers != "f")
        case .dvorakCommandY: #expect(event.charactersIgnoringModifiers == "f")
        case .latinF, .russianA: break
        }
    }

    /// General's Shortcuts and Snap Zones links call the same `show(_:)` as a page request.
    /// Offscreen, SwiftUI exposes no pressable element for a link, so the request drives it.
    @Test(arguments: [SettingsDestination.shortcuts, .snapZones])
    func openingALinkedPageWhileSearchingClearsTheSearch(destination: SettingsDestination) async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        let shell = try ShellWindow(model: model, selection: .general)
        defer { shell.close() }
        try await shell.waitFor("the unfiltered sidebar") { shell.sidebarRows == Self.unfilteredRowCount }
        try shell.type("dock icon")
        try await shell.waitFor("the searched sidebar") {
            shell.findBox?.stringValue == "dock icon" && shell.sidebarRows == nil && shell.pageSubtitleIsShown(.general)
        }
        model.requestedSettingsDestination = destination
        let row = destination == .shortcuts ? 7 : 8
        try await shell.waitFor("the \(destination.rawValue) page with an empty search") {
            model.requestedSettingsDestination == nil && shell.findBox?.stringValue == ""
                && shell.sidebarRows == Self.unfilteredRowCount && shell.selectedSidebarRow == row
                && shell.pageSubtitleIsShown(destination)
        }
    }

    @Test func workspaceToolsShareTheWindowHistoryAndDoNotStartFeaturesOnVisit() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let runtime = WorkspaceRuntime(model: f.model, defaults: MemoryDefaults(),
                                       store: WorkspaceStore(url: f.root.appendingPathComponent("Workspaces.json")))
        defer { runtime.stop() }
        let shell = try ShellWindow(model: f.model, selection: .windowSwitcher, width: 980, height: 676)
        defer { shell.close() }
        let window = shell.window
        try await shell.waitFor("the switcher in Settings") {
            shell.pageSubtitleIsShown(.windowSwitcher) && shell.switchCount > 0
        }
        let reads = f.system.completeSweepCount
        for (index, page) in SettingsDestination.switchingDestinations.enumerated() {
            f.model.requestedSettingsDestination = page
            try await shell.waitFor("the \(page.rawValue) page") {
                shell.pageSubtitleIsShown(page) && shell.selectedSidebarRow == 12 + index
                    && f.model.requestedSettingsDestination == nil
            }
            #expect(shell.window === window)
        }
        #expect(AXProbe.press(try #require(shell.element(labelled: "Back"))))
        try await shell.waitFor("Window Switcher after Back") { shell.pageSubtitleIsShown(.windowSwitcher) }
        #expect(AXProbe.press(try #require(shell.element(labelled: "Forward"))))
        try await shell.waitFor("Desktop Bar after Forward") { shell.pageSubtitleIsShown(.desktopBar) }
        #expect(f.system.completeSweepCount == reads)
        #expect(!runtime.switching.dock && !f.model.windowPreviews.requested && runtime.trigger == .off)

        try shell.type("unmatched-setting-query")
        try await shell.waitFor("no matches") { shell.element(labelled: "Clear Search") != nil }
        let desk = try #require(f.system.desktopObservation?.currentSpace(on: f.other.id))
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [desk]
        f.system.desktopObservation?.desktopOrder[f.other.id] = [desk]
        let target = try #require(runtime.continuitySettings(on: f.other.id)?.desktop)
        runtime.showContinuity(on: f.other.id, suggestedFile: f.url.lastPathComponent, requiring: target)
        try await shell.waitFor("targeted workspace settings") {
            shell.pageSubtitleIsShown(.workspaces) && shell.findBox?.stringValue == ""
        }
        try await shell.waitFor("workspace name and launch choice") {
            shell.workspaceName != nil && shell.rows.titles.contains("Ask to Restore on Launch")
        }
        #expect(!runtime.setup.restoreOnLaunch)
        let field = try #require(shell.workspaceName)
        try shell.type("Research", in: field)
        try await shell.waitFor("the workspace name") { shell.workspaceName?.stringValue == "Research" }
        f.model.requestedSettingsDestination = .desktopBar
        try await shell.waitFor("Desktop Bar from Workspaces") { shell.pageSubtitleIsShown(.desktopBar) }
        #expect(AXProbe.press(try #require(shell.element(labelled: "Back"))))
        try await shell.waitFor("the workspace name after Back") {
            shell.pageSubtitleIsShown(.workspaces) && shell.workspaceName?.stringValue == "Research"
        }
        #expect(runtime.takeContinuityRequest() == nil)
        // The page keeps a typed name when the user leaves it.
        #expect(runtime.bindings.catalog.entries.map(\.name) == ["Research"])
        #expect(f.system.frameWriteCounts.isEmpty && f.system.raiseRequests.isEmpty)
    }

    /// While the configuration cannot be saved, a strip under the page header says why, on every page, Saved
    /// Layouts (which draws its own header) included. It stays in the page column at the minimum width.
    @Test(arguments: [SettingsDestination.general, .savedLayouts])
    func aSaveWarningSitsUnderThePageHeader(destination: SettingsDestination) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "configuration.json")
        try Data("broken JSON".utf8).write(to: file)
        let system = FakeAppWindowSystem()
        let model = makeOffscreenModel(store: ConfigurationStore(fileURL: file), system: system, startRuntime: false)
        let reason = try #require(model.configurationSaveBlockedReason)
        let shell = try ShellWindow(model: model, selection: destination, width: 980, height: 692)
        defer { shell.close() }
        let subtitle = String(destination.subtitle.prefix(20))
        try await shell.waitFor("the warning, the page subtitle and the split view") {
            shell.element(containing: String(reason.prefix(24))) != nil && shell.element(containing: subtitle) != nil
                && shell.splitView?.arrangedSubviews.count ?? 0 >= 2
        }
        // Accessibility frames are in screen points, with y growing upward.
        let warning = AXProbe.frame(try #require(shell.element(containing: String(reason.prefix(24)))))
        let header = AXProbe.frame(try #require(shell.element(containing: subtitle)))
        let split = try #require(shell.splitView)
        let sidebar = split.arrangedSubviews[0]
        let sidebarRight = shell.window.convertToScreen(sidebar.convert(sidebar.bounds, to: nil)).maxX
        #expect(warning.maxY <= header.minY + 0.5, "Warning \(warning) must sit under the page header \(header)")
        #expect(warning.minX >= sidebarRight - 0.5, "Warning \(warning) must stay in the page column (sidebar ends at \(sidebarRight))")
        #expect(warning.width > 0 && warning.maxX <= shell.window.frame.maxX + 0.5)

        // A search that matches no page keeps the warning in view.
        try shell.type("zzqx")
        try await shell.waitFor("the no-match view") { shell.element(labelled: "Clear Search") != nil }
        let duringSearch = AXProbe.frame(try #require(shell.element(containing: String(reason.prefix(24)))))
        #expect(duringSearch.minX >= sidebarRight - 0.5)
        // It stays at the top of the page column, not in the middle beside the no-match view.
        let column = split.arrangedSubviews[1]
        let columnTop = shell.window.convertToScreen(column.convert(column.bounds, to: nil)).maxY
        #expect(columnTop - duringSearch.maxY <= 60, "Warning top \(duringSearch.maxY) must be near the column top \(columnTop)")
        // Clearing the search puts it back under the page header.
        try shell.type("")
        try await shell.waitFor("the page header again") { shell.element(containing: subtitle) != nil }
        let cleared = AXProbe.frame(try #require(shell.element(containing: String(reason.prefix(24)))))
        let headerAgain = AXProbe.frame(try #require(shell.element(containing: subtitle)))
        #expect(cleared.maxY <= headerAgain.minY + 0.5, "Warning \(cleared) must sit under the page header \(headerAgain)")
    }
}

/// An offscreen Settings window and the AppKit handles a test reads from it.
@MainActor struct ShellWindow {
    let model: BetterTileModel
    let host: SettingsSnapshotHost
    /// The weight each sidebar label last drew with.
    let labelWeights = SettingsSidebarWeightProbe()
    let rows = SettingsRowProbe()

    var window: NSWindow { host.window }

    init(model: BetterTileModel? = nil, selection: SettingsDestination,
         width: Double = 1060, height: Double = 760) throws {
        self.model = model ?? makeModel(system: FakeAppWindowSystem())
        host = try SettingsSnapshotHost(
            // SwiftUI builds its accessibility tree only while accessibility is in use.
            SettingsTestFactory.makeSettingsView(model: self.model, openSetup: {}, selection: selection)
                .environment(\.accessibilityEnabled, true)
                .environment(\.settingsRowProbe, rows)
                .environment(\.settingsSidebarWeightProbe, labelWeights),
            dark: false, width: width, height: height, fitHeight: false, settleFixedHeight: false)
    }

    func close() {
        host.close()
        model.shutdown()
    }

    func waitFor(_ description: String, _ ready: () -> Bool) async throws {
        var held = 0
        try await waitForSettingsUI(description, in: host.view, timeout: .seconds(10)) {
            held = ready() ? held + 1 : 0
            return held >= 3
        }
    }

    // MARK: AppKit views

    private func views<T: NSView>(_ type: T.Type, in view: NSView? = nil) -> [T] {
        let root = view ?? host.view
        return ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(type, in: $0) }
    }

    var findBox: NSTextField? {
        views(NSTextField.self).first { $0.placeholderString == "Search settings" }
    }

    var findBoxIsFocused: Bool {
        guard let findBox, let responder = window.firstResponder else { return false }
        return responder === findBox || (findBox.currentEditor().map { $0 === responder } ?? false)
    }

    /// The sidebar list, not a list a page may contain.
    var outline: NSOutlineView? {
        guard let sidebar = splitView?.arrangedSubviews.first else { return nil }
        return views(NSOutlineView.self, in: sidebar).first
    }
    var splitView: NSSplitView? { views(NSSplitView.self).first }
    /// Table and outline views in the page column.
    var pageTables: [NSTableView] {
        guard let split = splitView, split.arrangedSubviews.count >= 2 else { return [] }
        return views(NSTableView.self, in: split.arrangedSubviews[1])
    }
    var sidebarRows: Int? { outline?.numberOfRows }

    var selectedSidebarRow: Int? {
        guard let row = outline?.selectedRow, row >= 0 else { return nil }
        return row
    }

    var sidebarWidth: CGFloat? {
        guard let split = splitView, split.arrangedSubviews.count >= 2 else { return nil }
        return split.arrangedSubviews[0].frame.width
    }

    var switchCount: Int { views(NSSwitch.self).count }

    var workspaceName: NSTextField? {
        views(NSTextField.self).first { ($0.placeholderAttributedString?.string ?? $0.placeholderString) == "Desktop 1" }
    }

    /// Replaces the text through the native field editor.
    func type(_ text: String, in input: NSTextField? = nil) throws {
        let field = try #require(input ?? findBox)
        if field.currentEditor() == nil { window.makeFirstResponder(field) }
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        if text.isEmpty {
            editor.deleteBackward(nil)
        } else {
            editor.insertText(text, replacementRange: editor.selectedRange())
        }
    }

    enum Key: UInt16 { case down = 125, up = 126, enter = 36 }

    /// Sends one key to the search field, as the keyboard does.
    func press(_ key: Key) throws {
        let text = switch key {
        case .down: "\u{F701}"
        case .up: "\u{F700}"
        case .enter: "\r"
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(try #require(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: key == .enter ? [] : [.numericPad, .function], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: key.rawValue)))
        }
    }

    // MARK: Search

    var search: SettingsSearchModel? { rows.search }
    /// The pages with results in the sidebar.
    var resultPages: Set<SettingsDestination> { Set(search?.sections.map(\.page) ?? []) }

    // MARK: Accessibility

    private var elements: [NSObject] { AXProbe.all(under: host.view) }

    func element(labelled text: String) -> NSObject? {
        elements.first { AXProbe.label($0) == text }
    }

    func element(containing text: String) -> NSObject? {
        elements.first {
            AXProbe.label($0).contains(text)
                || AXProbe.string($0, #selector(NSAccessibilityProtocol.accessibilityValue))?.contains(text) == true
        }
    }

    func hasElement(labelled text: String) -> Bool {
        elements.contains { AXProbe.label($0).contains(text) }
    }

    /// The page header combines the title and subtitle, so the subtitle identifies the shown page.
    func pageSubtitleIsShown(_ destination: SettingsDestination) -> Bool {
        hasElement(labelled: destination.subtitle)
    }
}

/// One key press as a keyboard layout produces it, built from the layout's own key table.
enum KeyPress: CaseIterable, CustomTestStringConvertible {
    case latinF, russianF, russianA, greekF, dvorakCommandF, dvorakCommandY

    var testDescription: String { "\(self)" }

    /// Whether macOS matches this press to a ⌘F menu shortcut.
    var isFind: Bool {
        switch self {
        case .latinF, .russianF, .greekF, .dvorakCommandF: true
        case .russianA, .dvorakCommandY: false
        }
    }

    private var layout: String {
        switch self {
        case .latinF: "com.apple.keylayout.US"
        case .russianF, .russianA: "com.apple.keylayout.Russian"
        case .greekF: "com.apple.keylayout.Greek"
        case .dvorakCommandF, .dvorakCommandY: "com.apple.keylayout.DVORAK-QWERTYCMD"
        }
    }

    private var keyCode: UInt16 {
        switch self {
        case .latinF, .russianF, .greekF, .dvorakCommandF: UInt16(kVK_ANSI_F)
        case .russianA: UInt16(kVK_ANSI_A)
        case .dvorakCommandY: UInt16(kVK_ANSI_Y)
        }
    }

    /// A ⌘ key-down whose two character strings are what the layout types with and without ⌘.
    func event(windowNumber: Int = 0) throws -> NSEvent {
        let withCommand = try Self.translate(keyCode, layout: layout, command: true)
        let plain = try Self.translate(keyCode, layout: layout, command: false)
        return try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: windowNumber, context: nil, characters: withCommand,
            charactersIgnoringModifiers: plain, isARepeat: false, keyCode: keyCode))
    }

    private static func translate(_ keyCode: UInt16, layout: String, command: Bool) throws -> String {
        let filter = [kTISPropertyInputSourceID as String: layout] as CFDictionary
        let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] ?? []
        let source = try #require(sources.first, "Keyboard layout \(layout) is not installed")
        let property = try #require(TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData))
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let status = data.withUnsafeBytes { bytes in
            UCKeyTranslate(
                bytes.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self), keyCode,
                UInt16(kUCKeyActionDown), command ? UInt32(cmdKey >> 8) & 0xFF : 0,
                UInt32(LMGetKbdType()), OptionBits(1 << kUCKeyTranslateNoDeadKeysBit),
                &deadKeys, characters.count, &length, &characters)
        }
        try #require(status == noErr)
        return String(utf16CodeUnits: characters, count: length)
    }
}
