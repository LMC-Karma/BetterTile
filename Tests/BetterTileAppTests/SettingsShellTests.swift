import AppKit
import Carbon
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

/// Behaviour of the Settings shell: search, sidebar filtering, auto-selection, page requests and ⌘F.
/// Each test drives the real window content through AppKit, as a person would.
@MainActor @Suite(.appTestApplication, .serialized, .settingsUI) struct SettingsShellTests {
    // Sidebar rows with an empty query: section headers count as rows.
    // General starts at 1. Window Management starts at 3. Switching & Dock starts at 11.
    private static let unfilteredRowCount = 4 + SettingsDestination.allCases.count

    @Test func aChangedQuerySelectsTheFirstMatchInCatalogueOrder() async throws {
        let shell = try ShellWindow(selection: .general)
        defer { shell.close() }
        try await shell.waitFor("the unfiltered sidebar") { shell.sidebarRows == Self.unfilteredRowCount }
        try shell.type("saved")
        // The sidebar lists Saved Layouts above Snap Zones, but the catalogue lists Snap Zones first.
        try await shell.waitFor("Snap Zones selected for “saved”") {
            shell.sidebarRows == 3 && shell.selectedSidebarRow == 2
        }
        #expect(shell.pageSubtitleIsShown(.snapZones))
        #expect(!shell.pageSubtitleIsShown(.savedLayouts))
    }

    @Test func aQueryThatStillMatchesKeepsTheSelection() async throws {
        let shell = try ShellWindow(selection: .menuBar)
        defer { shell.close() }
        try await shell.waitFor("the Menu Bar page") { shell.selectedSidebarRow == 8 }
        try shell.type("drag")
        // “drag” matches General, Snap Zones and Menu Bar; Menu Bar stays selected.
        try await shell.waitFor("Menu Bar kept for “drag”") {
            shell.sidebarRows == 5 && shell.selectedSidebarRow == 4 && shell.pageSubtitleIsShown(.menuBar)
        }
        try shell.type("reorder")
        try await shell.waitFor("Menu Bar kept for “reorder”") {
            shell.sidebarRows == 2 && shell.selectedSidebarRow == 1 && shell.pageSubtitleIsShown(.menuBar)
        }
    }

    @Test func aQueryWithNoMatchKeepsTheSelectionForWhenItClears() async throws {
        let shell = try ShellWindow(selection: .shortcuts)
        defer { shell.close() }
        try await shell.waitFor("the Shortcuts page") { shell.switchCount == 1 }
        try shell.type("zzqx")
        try await shell.waitFor("an empty sidebar") { shell.sidebarRows == 0 }
        try await shell.waitFor("no page switches") { shell.switchCount == 0 }
        try await shell.waitFor("the no-result detail") { shell.element(labelled: "Clear Search") != nil }
        try shell.type("")
        try await shell.waitFor("the Shortcuts page again") {
            shell.switchCount == 1 && shell.sidebarRows == Self.unfilteredRowCount && shell.selectedSidebarRow == 6
        }
    }

    @Test(arguments: [("reorder", 2), ("keyboard", 7), ("", 4 + 12)])
    func sectionsWithoutAMatchDisappear(query: String, rows: Int) async throws {
        let shell = try ShellWindow(selection: .general)
        defer { shell.close() }
        try await shell.waitFor("the unfiltered sidebar") { shell.sidebarRows == Self.unfilteredRowCount }
        try shell.type(query)
        try await shell.waitFor("\(rows) sidebar rows for “\(query)”") { shell.sidebarRows == rows }
    }

    @Test(arguments: ClearPath.allCases)
    func everyClearPathEmptiesTheQuery(path: ClearPath) async throws {
        let shell = try ShellWindow(selection: .general)
        defer { shell.close() }
        try await shell.waitFor("the unfiltered sidebar and search field") {
            shell.sidebarRows == Self.unfilteredRowCount && shell.findBox != nil
        }
        try shell.type(path == .detailButton ? "zzqx" : "keyboard")
        try await shell.waitFor("the searched sidebar") { shell.sidebarRows != Self.unfilteredRowCount }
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

    @Test func commandYOnACommandQWERTYLayoutLeavesFocusWhereItIs() async throws {
        let shell = try ShellWindow(selection: .shortcuts)
        defer { shell.close() }
        try await shell.waitFor("the Shortcuts page") { shell.switchCount == 1 }
        let outline = try #require(shell.outline)
        shell.window.makeFirstResponder(outline)
        // The key whose Dvorak letter is F; with ⌘ held this layout types Y.
        _ = shell.window.performKeyEquivalent(with: try KeyPress.dvorakCommandY.event(windowNumber: shell.window.windowNumber))
        try await shell.waitFor("focus still in the sidebar") { shell.window.firstResponder === outline }
        #expect(!shell.findBoxIsFocused)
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

    @Test func theFindShortcutNeedsCommandAlone() throws {
        func event(_ modifiers: NSEvent.ModifierFlags, type: NSEvent.EventType = .keyDown) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        }
        #expect(FindShortcutCatcher.isFindShortcut(try event(.command)))
        #expect(FindShortcutCatcher.isFindShortcut(try event([.command, .capsLock])))
        #expect(!FindShortcutCatcher.isFindShortcut(try event([])))
        #expect(!FindShortcutCatcher.isFindShortcut(try event([.command, .shift])))
        #expect(!FindShortcutCatcher.isFindShortcut(try event([.command, .option])))
        #expect(!FindShortcutCatcher.isFindShortcut(try event([.command, .control])))
        #expect(!FindShortcutCatcher.isFindShortcut(try event(.command, type: .keyUp)))
    }

    /// General's Shortcuts and Snap Zones links call the same `show(_:)` as a page request.
    /// Offscreen, SwiftUI exposes no pressable element for a link, so the request drives it.
    @Test(arguments: [SettingsDestination.shortcuts, .snapZones])
    func openingALinkedPageWhileSearchingClearsTheSearch(destination: SettingsDestination) async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        let shell = try ShellWindow(model: model, selection: .general)
        defer { shell.close() }
        try await shell.waitFor("the unfiltered sidebar") { shell.sidebarRows == Self.unfilteredRowCount }
        // “drag” keeps General shown and lists both linked pages.
        try shell.type("drag")
        try await shell.waitFor("the searched sidebar") {
            shell.findBox?.stringValue == "drag" && shell.sidebarRows == 5 && shell.pageSubtitleIsShown(.general)
        }
        model.requestedSettingsDestination = destination
        let row = destination == .shortcuts ? 6 : 7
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
                shell.pageSubtitleIsShown(page) && shell.selectedSidebarRow == 11 + index
                    && f.model.requestedSettingsDestination == nil
            }
            #expect(shell.window === window)
        }
        #expect(AXProbe.press(try #require(shell.element(labelled: "Back"))))
        try await shell.waitFor("Window Previews after Back") { shell.pageSubtitleIsShown(.windowPreviews) }
        #expect(AXProbe.press(try #require(shell.element(labelled: "Forward"))))
        try await shell.waitFor("Desktop Bar after Forward") { shell.pageSubtitleIsShown(.desktopBar) }
        #expect(f.system.completeSweepCount == reads)
        #expect(!runtime.switching.dock && !f.model.windowPreviews.requested && runtime.trigger == .off)

        try shell.type("unmatched-setting-query")
        try await shell.waitFor("no matches") { shell.sidebarRows == 0 }
        let desk = try #require(f.system.desktopObservation?.currentSpace(on: f.other.id))
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [desk]
        f.system.desktopObservation?.desktopOrder[f.other.id] = [desk]
        let target = try #require(runtime.continuitySettings(on: f.other.id)?.desktop)
        runtime.showContinuity(on: f.other.id, suggestedFile: f.url.lastPathComponent, requiring: target)
        try await shell.waitFor("targeted workspace settings") {
            shell.pageSubtitleIsShown(.workspaces) && shell.findBox?.stringValue == ""
        }
        #expect(shell.switchCount == 2)
        let field = try #require(shell.workspaceName)
        try shell.type("Research", in: field)
        try await shell.waitFor("the workspace name") { shell.workspaceName?.stringValue == "Research" }
        f.model.requestedSettingsDestination = .desktopBar
        try await shell.waitFor("Desktop Bar from Workspaces") { shell.pageSubtitleIsShown(.desktopBar) }
        #expect(AXProbe.press(try #require(shell.element(labelled: "Back"))))
        try await shell.waitFor("the unfinished workspace name after Back") {
            shell.pageSubtitleIsShown(.workspaces) && shell.workspaceName?.stringValue == "Research"
        }
        #expect(runtime.takeContinuityRequest() == nil)
        #expect(runtime.bindings.catalog.entries.isEmpty)
        #expect(f.system.frameWriteCounts.isEmpty && f.system.raiseRequests.isEmpty)
    }

    @Test func generalLinksOpenTheirOwnPages() {
        var opened: [SettingsDestination] = []
        let links = GeneralLinkActions(show: { opened.append($0) })
        links.openShortcuts()
        links.openSnapZones()
        links.openWindowLayout()
        #expect(opened == [.shortcuts, .snapZones, .windowLayout])
    }

    @Test func aRequestBeforeTheWindowExistsOpensThatPage() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        model.requestedSettingsDestination = .menuBar
        let shell = try ShellWindow(model: model, selection: .general)
        defer { shell.close() }
        try await shell.waitFor("the requested Menu Bar page") {
            model.requestedSettingsDestination == nil && shell.selectedSidebarRow == 8 && shell.pageSubtitleIsShown(.menuBar)
        }
    }

    /// Every page shows its header once. Saved Layouts draws its own header, with its buttons, and the shell
    /// draws none over it.
    @Test(arguments: SettingsDestination.allCases)
    func everyPageHasOneHeader(destination: SettingsDestination) async throws {
        let shell = try ShellWindow(selection: destination)
        defer { shell.close() }
        try await shell.waitFor("the sidebar") { shell.sidebarRows == Self.unfilteredRowCount }
        try await shell.waitFor("the \(destination.rawValue) header") { shell.pageSubtitleIsShown(destination) }
        #expect(shell.elementCount(labelled: destination.subtitle) == 1)
    }

    @Test func backAndForwardMoveThroughTheVisitedPages() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        let shell = try ShellWindow(model: model, selection: .general)
        defer { shell.close() }
        try await shell.waitFor("the General page") { shell.pageSubtitleIsShown(.general) }
        model.requestedSettingsDestination = .menuBar
        try await shell.waitFor("the Menu Bar page") { shell.selectedSidebarRow == 8 && shell.pageSubtitleIsShown(.menuBar) }
        try await shell.waitFor("the Back button") { shell.element(labelled: "Back") != nil }
        #expect(AXProbe.press(try #require(shell.element(labelled: "Back"))))
        try await shell.waitFor("General again") { shell.selectedSidebarRow == 1 && shell.pageSubtitleIsShown(.general) }
        try await shell.waitFor("the Forward button") { shell.element(labelled: "Forward") != nil }
        #expect(AXProbe.press(try #require(shell.element(labelled: "Forward"))))
        try await shell.waitFor("Menu Bar again") { shell.selectedSidebarRow == 8 && shell.pageSubtitleIsShown(.menuBar) }
    }

    /// The selected row's label is semibold and the others regular. The weight follows the
    /// selection on every move, including Back, for the row that loses it and the row that gains it.
    /// The shell records the weight each row's label draws with; a cached bitmap of the whole window
    /// shows no sidebar text on the macOS 26 CI runner, so the ink check renders the label on its own.
    @Test func theSelectedRowLabelIsTheOnlyBoldOne() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        let shell = try ShellWindow(model: model, selection: .general)
        defer { shell.close() }
        let weights = shell.labelWeights
        func onlyBold(_ destination: SettingsDestination) -> Bool {
            weights.weights.count == SettingsDestination.allCases.count
                && weights.weights.allSatisfy { $0.value == ($0.key == destination ? .semibold : .regular) }
        }
        // Sidebar rows: 1 General, 6 Shortcuts, 7 Snap Zones.
        try await shell.waitFor("the General page") { shell.selectedSidebarRow == 1 && onlyBold(.general) }
        model.requestedSettingsDestination = .snapZones
        try await shell.waitFor("Snap Zones") {
            shell.selectedSidebarRow == 7 && shell.pageSubtitleIsShown(.snapZones) && onlyBold(.snapZones)
        }
        model.requestedSettingsDestination = .shortcuts
        try await shell.waitFor("Shortcuts") {
            shell.selectedSidebarRow == 6 && shell.pageSubtitleIsShown(.shortcuts) && onlyBold(.shortcuts)
        }
        try await shell.waitFor("the Back button") { shell.element(labelled: "Back") != nil }
        #expect(AXProbe.press(try #require(shell.element(labelled: "Back"))))
        try await shell.waitFor("Snap Zones again") {
            shell.selectedSidebarRow == 7 && shell.pageSubtitleIsShown(.snapZones) && onlyBold(.snapZones)
        }
    }

    /// A semibold sidebar label carries clearly more ink than the same label in regular weight, in both
    /// appearances and at both display scales.
    @Test(arguments: [false, true])
    func aSemiboldSidebarLabelDrawsMoreInkThanARegularOne(dark: Bool) throws {
        func ink(_ destination: SettingsDestination, _ weight: Font.Weight, scale: Double) throws -> Double {
            let renderer = ImageRenderer(content: Text(destination.rawValue)
                .font(SettingsFont.sidebarRow).fontWeight(weight)
                .foregroundStyle(SettingsColor.text1)
                .environment(\.colorScheme, dark ? .dark : .light))
            renderer.scale = scale
            let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            var total = 0.0
            for y in 0 ..< bitmap.pixelsHigh {
                for x in 0 ..< bitmap.pixelsWide { total += Double(bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) }
            }
            return total
        }
        for destination in [SettingsDestination.general, .snapZones, .applicationRules] {
            for scale in [1.0, 2.0] {
                let regular = try ink(destination, .regular, scale: scale)
                let semibold = try ink(destination, .semibold, scale: scale)
                #expect(regular > 0)
                #expect(semibold > regular * 1.08, "\(destination.rawValue) \(scale)x: \(semibold) vs \(regular)")
            }
        }
    }

    /// Back can return to a page that the current search hides; the search then clears so the page
    /// and its sidebar row show.
    @Test func goingBackToAPageTheSearchHidesClearsTheSearch() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        let shell = try ShellWindow(model: model, selection: .layoutWheel)
        defer { shell.close() }
        try await shell.waitFor("the Layout Wheel page") { shell.pageSubtitleIsShown(.layoutWheel) }
        model.requestedSettingsDestination = .menuBar
        try await shell.waitFor("the Menu Bar page") { shell.pageSubtitleIsShown(.menuBar) }
        try shell.type("reorder")
        try await shell.waitFor("Menu Bar kept for “reorder”") { shell.sidebarRows == 2 && shell.pageSubtitleIsShown(.menuBar) }
        #expect(!SettingsDestination.layoutWheel.matchesSearch("reorder"))
        try await shell.waitFor("the Back button") { shell.element(labelled: "Back") != nil }
        #expect(AXProbe.press(try #require(shell.element(labelled: "Back"))))
        try await shell.waitFor("the Layout Wheel page with an empty search") {
            shell.findBox?.stringValue == "" && shell.sidebarRows == Self.unfilteredRowCount
                && shell.selectedSidebarRow == 9 && shell.pageSubtitleIsShown(.layoutWheel)
        }
    }

    /// A page the search picked is not a visit: Back returns to the page chosen before it.
    @Test func aPageTheSearchPickedIsNotAVisit() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        let shell = try ShellWindow(model: model, selection: .general)
        defer { shell.close() }
        try await shell.waitFor("the General page") { shell.pageSubtitleIsShown(.general) }
        model.requestedSettingsDestination = .shortcuts
        try await shell.waitFor("the Shortcuts page") { shell.pageSubtitleIsShown(.shortcuts) }
        try shell.type("reorder")
        try await shell.waitFor("Menu Bar for “reorder”") { shell.pageSubtitleIsShown(.menuBar) }
        try await shell.waitFor("the Back button") { shell.element(labelled: "Back") != nil }
        #expect(AXProbe.press(try #require(shell.element(labelled: "Back"))))
        try await shell.waitFor("General, not Shortcuts") {
            shell.pageSubtitleIsShown(.general) && shell.findBox?.stringValue == ""
        }
        #expect(!shell.pageSubtitleIsShown(.shortcuts))
    }

    /// From Shortcuts, the search picks General; Back and then Forward return to Shortcuts, and
    /// the search clears because Shortcuts does not match it.
    @Test func forwardAfterASearchPickReturnsToTheChosenPage() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        let shell = try ShellWindow(model: model, selection: .general)
        defer { shell.close() }
        try await shell.waitFor("the General page") { shell.pageSubtitleIsShown(.general) }
        model.requestedSettingsDestination = .shortcuts
        try await shell.waitFor("the Shortcuts page") { shell.pageSubtitleIsShown(.shortcuts) }
        try shell.type("privacy")
        #expect(!SettingsDestination.shortcuts.matchesSearch("privacy"))
        try await shell.waitFor("General for “privacy”") { shell.pageSubtitleIsShown(.general) }
        try await shell.waitFor("the Back button") { shell.element(labelled: "Back") != nil }
        #expect(AXProbe.press(try #require(shell.element(labelled: "Back"))))
        try await shell.waitFor("General after Back") { shell.pageSubtitleIsShown(.general) }
        #expect(AXProbe.press(try #require(shell.element(labelled: "Forward"))))
        try await shell.waitFor("Shortcuts with an empty search") {
            shell.pageSubtitleIsShown(.shortcuts) && shell.findBox?.stringValue == ""
        }
    }

    /// The page header sits beside the window buttons, so the sidebar under them never collapses.
    @Test func theSidebarDoesNotCollapse() async throws {
        let shell = try ShellWindow(selection: .general)
        defer { shell.close() }
        try await shell.waitFor("the split view") { (shell.sidebarWidth ?? 0) > 150 }
        let controller = try #require(shell.splitView?.delegate as? NSSplitViewController)
        controller.toggleSidebar(nil)
        try await shell.waitFor("the sidebar shown again") {
            (shell.sidebarWidth ?? 0) > 150 && controller.splitViewItems.first?.isCollapsed == false
        }
    }

    /// Per-App Rules has its own list. Opening Settings on it turns off only the sidebar's highlight.
    @Test func openingOnPerAppRulesLeavesThePageListAlone() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        model.configuration.applicationRules.set(.ignoreEverywhere, for: "test.rule")
        let shell = try ShellWindow(model: model, selection: .applicationRules)
        defer { shell.close() }
        try await shell.waitFor("the sidebar without its highlight") {
            shell.outline?.selectionHighlightStyle == NSTableView.SelectionHighlightStyle.none
        }
        let pageTables = shell.pageTables
        #expect(!pageTables.isEmpty, "Per-App Rules shows its list")
        // Even at its own centre, a page list is never taken for the sidebar.
        for table in pageTables {
            let centre = table.convert(NSPoint(x: table.visibleRect.midX, y: table.visibleRect.midY), to: nil)
            #expect(!SidebarHighlightRemover.FinderView.isSidebar(table, covering: centre))
        }
        let sidebar = try #require(shell.outline)
        let sidebarCentre = sidebar.convert(NSPoint(x: sidebar.visibleRect.midX, y: sidebar.visibleRect.midY), to: nil)
        #expect(SidebarHighlightRemover.FinderView.isSidebar(sidebar, covering: sidebarCentre))
    }

    /// Only the glass pill marks the selected row; the list keeps its selection and keyboard moves.
    @Test func theSidebarDrawsNoSystemSelectionHighlight() async throws {
        let shell = try ShellWindow(selection: .snapZones)
        defer { shell.close() }
        try await shell.waitFor("the plain sidebar list") {
            shell.outline?.selectionHighlightStyle == NSTableView.SelectionHighlightStyle.none && shell.selectedSidebarRow == 7
        }
    }

    @Test(arguments: [1060.0, 980.0])
    func sidebarStaysWithinItsColumnLimits(width: Double) async throws {
        let shell = try ShellWindow(selection: .general, width: width, height: 760)
        defer { shell.close() }
        try await shell.waitFor("the sidebar to have a width") { (shell.sidebarWidth ?? 0) > 0 }
        let sidebar = try #require(shell.sidebarWidth)
        // The ideal width is 210 pt, but the split view treats it as a hint and some test machines
        // settle a few points away from it, so the test checks the column limits.
        #expect(sidebar >= 198 && sidebar <= 240, "Sidebar is \(sidebar) pt wide")
    }

    @Test func matchingTrimsAndLowerCasesButComparesInnerTextAsTyped() {
        #expect(SettingsDestination.allCases.allSatisfy { $0.matchesSearch(" \t\n ") })
        #expect(SettingsDestination.shortcuts.matchesSearch("left half"))
        #expect(!SettingsDestination.shortcuts.matchesSearch("left  half"))
        #expect(SettingsDestination.savedLayouts.matchesSearch("JSON"))
        #expect(SettingsDestination.savedLayouts.matchesSearch("json"))
        #expect(SettingsDestination.menuBar.matchesSearch("reorder"))
        #expect(!SettingsDestination.menuBar.matchesSearch("réorder"))
        #expect(SettingsDestination.allCases.filter { $0.matchesSearch("saved") } == [.snapZones, .savedLayouts])
    }

    /// While the configuration cannot be saved, a strip under the page header says why, on every page, Saved
    /// Layouts (which draws its own header) included. It stays in the page column at the minimum width.
    @Test(arguments: [SettingsDestination.general, .savedLayouts, .applicationRules])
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
@MainActor private struct ShellWindow {
    let model: BetterTileModel
    let host: SettingsSnapshotHost
    /// The weight each sidebar label last drew with.
    let labelWeights = SettingsSidebarWeightProbe()

    var window: NSWindow { host.window }

    init(model: BetterTileModel? = nil, selection: SettingsDestination,
         width: Double = 1060, height: Double = 760) throws {
        self.model = model ?? makeModel(system: FakeAppWindowSystem())
        host = try SettingsSnapshotHost(
            // SwiftUI builds its accessibility tree only while accessibility is in use.
            SettingsTestFactory.makeSettingsView(model: self.model, openSetup: {}, selection: selection)
                .environment(\.accessibilityEnabled, true)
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
        views(NSTextField.self).first { $0.placeholderString == "Desktop 1" }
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

    func elementCount(labelled text: String) -> Int {
        elements.count { AXProbe.label($0).contains(text) }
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
