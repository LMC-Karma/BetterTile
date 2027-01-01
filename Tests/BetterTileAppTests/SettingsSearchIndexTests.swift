import AppKit
import BetterTileCore
import BetterTileMacOS
import Foundation
import SwiftUI
import Testing
@testable import BetterTileApp

/// The index against the real pages: every row and group on a page has an entry, and every entry leads to a
/// control that shows and is marked.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct SettingsSearchIndexTests {
    @Test func everyEntryHasItsOwnKeyAndKnownParents() {
        let entries = SettingsSearchIndex.entries
        #expect(Dictionary(grouping: entries, by: \.key).filter { $0.value.count > 1 }.isEmpty)
        for entry in entries {
            let known = entry.parents.contains { SettingsSearchIndex.byKey[$0] != nil }
            #expect(entry.key.kind == .page || known, "\(entry.title) has no parent in the index")
        }
        for command in AppCommand.catalog where command.exclusion(on: .shortcut) == nil {
            #expect(SettingsSearchIndex.byKey[.init(page: .shortcuts, kind: .setting, title: command.title)] != nil,
                    "\(command.title) has no entry")
        }
        for page in SettingsDestination.allCases { #expect(SettingsSearchIndex.byKey[.page(page)] != nil) }
    }

    /// Reads the titles written in the source, so a row that only shows in a rare state counts too. The index
    /// holds the rows of its own build, so a row that only the other build shows does not count.
    @Test func everyRowAndGroupWrittenInTheSourceHasAnEntry() throws {
        let indexed = Set(SettingsSearchIndex.entries.map(\.title)).union(SettingsSearchIndex.untitledGroups.map(\.title))
        let pattern = /(SettingsRow|SettingsGroup|StepperRow)\(\s*(?:searchTitle:\s*)?"([^"\\]+)"(?:,\s*searchTitle:\s*"([^"]*)")?(?=\s*[,)])/
        var found = 0
        for (file, text) in try Self.sources() {
            for match in Self.compiledLines(of: text).matches(of: pattern) {
                let title = String(match.3 ?? match.2)
                guard !title.isEmpty else { continue }
                found += 1
                #expect(indexed.contains(title), "\(file): “\(title)” has no entry in SettingsSearchIndex")
            }
        }
        #expect(found > 80, "The pattern must still find the rows: \(found)")
    }

    /// Leaves out what `#if DEBUG` and `#if !DEBUG` keep from this build. Any other condition keeps all its
    /// branches, so a row under it still needs an entry.
    private static func compiledLines(of text: String) -> String {
        #if DEBUG
        let isDebug = true
        #else
        let isDebug = false
        #endif
        // After a known true branch, no later branch can count. Treat
        // other conditions as possible so the check cannot hide a row.
        var open: [(counts: Bool, taken: Bool)] = []
        return text.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            let directive = line.drop(while: \.isWhitespace)
            if directive.hasPrefix("#if ") || directive.hasPrefix("#elseif ") {
                let taken = directive.hasPrefix("#elseif ") && open.popLast()?.taken == true
                let condition = directive.drop(while: { !$0.isWhitespace }).trimmingCharacters(in: .whitespaces)
                let matches = condition == (isDebug ? "DEBUG" : "!DEBUG")
                let excluded = condition == (isDebug ? "!DEBUG" : "DEBUG")
                open.append((!taken && !excluded, taken || matches))
            } else if directive.hasPrefix("#else"), let prior = open.popLast() {
                open.append((!prior.taken, true))
            } else if directive.hasPrefix("#endif") {
                _ = open.popLast()
            }
            return open.allSatisfy(\.counts)
        }.joined(separator: "\n")
    }

    private static func sources() throws -> [(file: String, text: String)] {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/BetterTileApp")
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
            .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    }

    /// Settings that a setup of this test cannot show, and why. The search lands on their parent.
    private static let unreached: [SettingsDestination: Set<String>] = [
        .general: unreachedUpdates,
        // Only while a layout is being edited, or after one was applied.
        .savedLayouts: ["Pane gap", "This pane", "Position and size", "Last Apply"],
        // Only when a workspace from an earlier launch has lost its desktop.
        .workspaces: ["Saved workspace"],
        // Only while macOS or another app holds the shortcut, or while macOS lacks shortcuts to desktops.
        .windowSwitcher: ["Shortcut paused", "Missing desktop shortcuts"],
        // Only between the request for Screen Recording and the answer.
        .windowPreviews: ["Waiting for access"],
        // Only while the sample is open, or while macOS lacks shortcuts to desktops.
        .desktopBar: ["Sample desktops", "Missing desktop shortcuts"],
    ]

    #if DEBUG
    /// Development builds have no updater, so the search lands on the row that says so.
    private static let unreachedUpdates: Set<String> = ["Automatically check for updates"]
    #else
    private static let unreachedUpdates: Set<String> = []
    #endif

    /// Goes through a page in each setup, in one window. Every native control is inside a setting the search knows.
    /// Every entry opens a control that shows and is marked, and each setting shows by itself in at least one setup.
    /// A later setup opens only the entries that no earlier one showed.
    @Test(arguments: SettingsDestination.allCases) func thePageAndTheIndexAgree(page: SettingsDestination) async throws {
        // A person closes a sheet; the test starts over instead. So the entries of one sheet come together, at the end.
        // The rows of the shortcut groups are one list, so the first row of each group stands for the others.
        var groups: Set<SettingsSearchReveal> = []
        let entries = SettingsSearchIndex.entries.filter { entry in
            guard entry.page == page else { return false }
            guard case .shortcutGroup? = entry.reveal, let group = entry.reveal else { return true }
            return groups.insert(group).inserted
        }
        let sheets = Dictionary(grouping: entries.filter { $0.reveal?.isSheet == true }, by: \.reveal)
        let runs = [entries.filter { $0.reveal?.isSheet != true }] + sheets.values
        var reached: Set<SettingsSearchKey> = []
        var loose: Set<String> = []
        for setup in SearchStage.Setup.allCases {
            for (number, run) in runs.enumerated() {
                let run = run.filter { !reached.contains($0.key) }
                guard number == 0 || !run.isEmpty else { continue }
                let stage = try SearchStage(setup)
                defer { stage.close() }
                stage.defaults.set(false, forKey: SearchStage.bindingsKey)
                let search = try #require(try await stage.open(page == .general ? .shortcuts : .general))
                if number == 0 {
                    search.navigator.page = page
                    try await waitForSettingsUI(page.rawValue, in: stage.host.view) { search.isShown(.page(page)) }
                    loose.formUnion(try await stage.settledControlsOutsideSettings(on: page))
                }
                for entry in run { try await open(entry, in: stage, search: search, reached: &reached) }
            }
        }
        #expect(Set(entries.filter { !reached.contains($0.key) }.map(\.title)) == Self.unreached[page] ?? [])
        #expect(loose == Self.looseControls[page] ?? [])
    }

    private func open(_ entry: SettingsSearchEntry, in stage: SearchStage, search: SettingsSearchModel,
                      reached: inout Set<SettingsSearchKey>) async throws {
        let name = "\(entry.page.rawValue) › \(entry.group ?? "") › \(entry.title), \(stage.setup)"
        stage.selectInLayout()
        search.phrase = entry.title
        #expect(search.visibleOrder.contains(entry.key), "“\(entry.title)” must find \(name)")
        search.choose(entry.key)
        try await waitForSettingsUI(name, in: stage.host.view, timeout: .seconds(8)) {
            // SwiftUI shows a sheet only on a real display, so here its control is mounted but not on screen.
            search.landing?.isChosen == true && search.landing.map { search.isShown($0.key) } == true
                && (stage.landingIsVisible || entry.reveal?.isSheet == true && search.landing?.key == entry.key)
        }
        let landing = try #require(search.landing)
        #expect(([entry.key] + entry.parents).contains(landing.key), "\(name) landed on \(landing.key)")
        #expect(landing.key.kind != .page || entry.key.kind == .page, "\(name) must land on a control, not the page title")
        // The mark of a parent that stands in for the setting follows in the next turn. Rows of the page before can
        // stay for a moment.
        var isMarked = false, unknown: [String] = []
        _ = await settleSettingsUI(in: stage.host.view, timeout: .seconds(2)) {
            isMarked = search.mark(for: landing.key) == .match || landing.key.kind == .page
            unknown = search.shownKeys.filter {
                SettingsSearchIndex.byKey[$0] == nil && !SettingsSearchIndex.untitledGroups.contains($0)
            }.map(\.title)
            return isMarked && unknown.isEmpty
        }
        #expect(isMarked, "\(name): \(landing.key) is not marked")
        #expect(unknown.isEmpty, "Without an entry: \(unknown)")
        if landing.key == entry.key { reached.insert(entry.key) }
    }

    /// Controls that change what a page lists or edits, not a setting.
    private static let looseControls: [SettingsDestination: Set<String>] = [
        .windowLayout: ["Choice “Manual, Adaptive, Tabbed”"],
        .shortcuts: ["Field “Search actions”"],
        // The switch is in the sample of the menu.
        .menuBar: ["Field “Search actions”", "PlatformSwitch"],
        .layoutWheel: ["Choice “Inner, Outer”"],
        // The switch is the rule's own, in the list of rules.
        .applicationRules: ["Field “Find an app”", "PlatformSwitch"],
    ]
}

/// The Settings view over fake windows, with a rule, a layout and a workspace when everything is on.
@MainActor private final class SearchStage {
    /// Whether the display bindings of Saved Layouts are open, the one section whose state is stored.
    static let bindingsKey = "savedLayoutsBindingsExpanded"
    enum Setup: CaseIterable { case fresh, everythingOn, other }

    let fixture: SavedLayoutActionFixture
    let runtime: WorkspaceRuntime
    let probe = SettingsRowProbe()
    let frames = SettingsFrameProbe()
    let defaults = MemoryDefaults()
    let editor: SavedLayoutEditor
    private(set) var host: SettingsSnapshotHost!

    let setup: Setup

    init(_ setup: Setup) throws {
        self.setup = setup
        let everythingOn = setup == .everythingOn
        fixture = try SavedLayoutActionFixture()
        editor = SavedLayoutEditor(files: fixture.files)
        for index in fixture.system.availableDisplays.indices {
            fixture.system.availableDisplays[index].persistentIdentifier = UUID().uuidString
        }
        fixture.system.desktopObservation?.desktopOrder[fixture.other.id] = [.init(rawValue: 2)]
        runtime = WorkspaceRuntime(model: fixture.model, defaults: MemoryDefaults(),
                                   store: WorkspaceStore(url: fixture.root.appending(path: "Workspaces.json")))
        fixture.model.workspaceRuntime = runtime
        fixture.model.updateConfiguration { configuration in
            configuration.focusEffects.isEnabled = everythingOn
            configuration.focusEffects.border = everythingOn ? .medium : .off
            configuration.focusEffects.dimming = everythingOn ? .medium : .off
            configuration.layoutWheel.isEnabled = everythingOn
            configuration.layoutWheel.levelCount = everythingOn ? .two : .one
            if everythingOn { configuration.applicationRules.set(.ignoreEverywhere, for: "test.rule") }
        }
        if everythingOn {
            let panes = SavedLayoutDocument(
                name: "Work", mode: .bento, layout: .split(axis: .vertical, ratios: [0.5, 0.5], children: [.slot("one"), .slot("two")]),
                slots: [.init(id: "one", bundleID: "com.apple.Safari"), .init(id: "two", bundleID: "com.apple.dt.Xcode")], paneGap: 6)
            let file = try fixture.files.create(SavedLayoutValidator.encode(panes))
            fixture.model.savedLayoutActions.refresh()
            #expect(editor.load(file))
            let display = DisplayFingerprint(uuid: "A", vendor: 1, model: 1, serial: 1, builtIn: false, name: "Studio",
                                             frame: .init(x: 0, y: 0, width: 1000, height: 800))
            var gone = display
            gone.uuid = "B"
            fixture.model.displayTriggerStore.bind(.init(layoutFile: file.lastPathComponent, enabled: true, displays: [display], target: 0))
            fixture.model.displayTriggerStore.bind(.init(layoutFile: "Missing.json", enabled: true, displays: [gone], target: 0))
            let desktop = try #require(runtime.continuitySettings(on: fixture.other.id))
            #expect(runtime.saveContinuity(desktop, name: "Work", defaultFile: file.lastPathComponent) == nil)
        }
        switch setup {
        case .fresh:
            #expect(editor.load(fixture.url))
        case .everythingOn: break
        case .other:
            try FileManager.default.removeItem(at: fixture.url)
            fixture.model.updateConfiguration {
                $0.layoutWheel.style = .grouped
                $0.defaultLayoutMode = .tabbed
            }
            runtime.switching.barPlacement = .left
            runtime.switching.matchDockSize = false
            #expect(runtime.setPersistence(true))
        }
    }

    /// Selects a pane or a window in the layout, as a click on the canvas does. Loading the layout clears it.
    func selectInLayout() {
        guard let document = editor.document else { return }
        if document.mode == .manual { editor.selectedRectangle = document.windows.first?.slot }
        else { editor.selectedPane = SavedLayoutCanvasGeometry.panes(document).first?.id }
    }

    func open(_ page: SettingsDestination) async throws -> SettingsSearchModel? {
        host = try SettingsSnapshotHost(
            SettingsTestFactory.makeSettingsView(model: fixture.model, openSetup: {}, selection: page, layoutEditor: editor)
                .defaultAppStorage(defaults)
                .environment(\.settingsFrameProbe, frames)
                .environment(\.settingsRowProbe, probe),
            dark: false, width: 1060, height: 760, fitHeight: false, settleFixedHeight: false)
        // The empty list of rules has no row that reports the search.
        if page == .applicationRules { _ = await settleSettingsUI(in: host.view, timeout: .seconds(1)) { probe.search != nil } }
        else { try await waitForSettingsUI("the first page", in: host.view) { probe.search != nil } }
        return probe.search
    }

    /// True when the view that carries the landing shows inside its scroll view.
    var landingIsVisible: Bool {
        func anchors(_ view: NSView) -> [NSView] {
            (view is SettingsSearchScroller.AnchorView ? [view] : []) + view.subviews.flatMap(anchors)
        }
        // A page title does not scroll, so it carries no anchor.
        if probe.search?.landing?.key.kind == .page { return true }
        return anchors(host.view).contains { anchor in
            let shown = anchor.visibleRect
            return shown.height >= min(anchor.bounds.height, 24) - 0.5 && shown.width > 40
        }
    }

    /// The native switches, choices, fields and sliders of the page column that sit outside every setting, so the
    /// search cannot point at them. A plain button is a command, such as "Reset to Default".
    func controlsOutsideSettings(on page: SettingsDestination) -> Set<String> {
        func controls(_ view: NSView) -> [NSControl] {
            if let control = view as? NSControl, !(control is NSScroller), !(control is NSTableView) { return [control] }
            return view.subviews.flatMap(controls)
        }
        // The probe keeps the frames of a page that left, so only the settings of this one count.
        let settings = SettingsSearchIndex.entries.filter { $0.page == page && $0.key.kind == .setting }
            .compactMap { frames.frames["search-setting-\($0.title)"]?.insetBy(dx: -1, dy: -1) }
        return Set(controls(host.view).compactMap { control in
            if let text = control as? NSTextField, !text.isEditable { return nil }
            // Only macOS 26 draws a pop-up menu with an AppKit control.
            if control is NSButton { return nil }
            let frame = control.convert(control.bounds, to: host.view)
            // The sidebar has the search field.
            guard frame.minX > 200, !settings.contains(where: { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }) else { return nil }
            if let field = control as? NSTextField { return "Field “\(field.placeholderString ?? "")”" }
            if let choice = control as? NSSegmentedControl {
                return "Choice “\((0..<choice.segmentCount).compactMap(choice.label(forSegment:)).joined(separator: ", "))”"
            }
            return "\(type(of: control))"
        })
    }

    /// The same, once it stays the same for four layout passes.
    func settledControlsOutsideSettings(on page: SettingsDestination) async throws -> Set<String> {
        var last: Set<String> = [], passes = 0
        try await waitForSettingsUI("the controls of the page", in: host.view) {
            let now = controlsOutsideSettings(on: page)
            passes = now == last ? passes + 1 : 0
            last = now
            return passes == 4
        }
        return last
    }

    func close() {
        host?.close()
        fixture.close()
    }
}
