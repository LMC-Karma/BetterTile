import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

/// The back and forward history of the Settings shell, and the sidebar's version line.
@MainActor @Suite(.appTestApplication) struct SettingsPageHistoryTests {
    @Test func aNewWindowHasNoHistory() {
        let navigator = SettingsNavigator(page: .general)
        #expect(!navigator.history.canGoBack)
        #expect(!navigator.history.canGoForward)
        navigator.goBack()
        navigator.goForward()
        #expect(navigator.page == .general)
    }

    @Test func backAndForwardRetraceTheVisitedPages() {
        let navigator = SettingsNavigator(page: .general)
        navigator.page = .shortcuts
        navigator.page = .snapZones
        navigator.goBack()
        #expect(navigator.page == .shortcuts)
        navigator.goBack()
        #expect(navigator.page == .general)
        #expect(!navigator.history.canGoBack)
        navigator.goForward()
        #expect(navigator.page == .shortcuts)
        navigator.goForward()
        #expect(navigator.page == .snapZones)
        #expect(!navigator.history.canGoForward)
        #expect(navigator.history.backPages == [.general, .shortcuts])
    }

    @Test func aVisitAfterGoingBackClearsTheForwardPages() {
        let navigator = SettingsNavigator(page: .general)
        navigator.page = .shortcuts
        navigator.goBack()
        #expect(navigator.history.canGoForward)
        navigator.page = .menuBar
        #expect(!navigator.history.canGoForward)
        #expect(navigator.history.backPages == [.general])
    }

    @Test func aReplacedPageIsNotAVisit() {
        let navigator = SettingsNavigator(page: .general)
        navigator.page = .shortcuts
        navigator.replacePage(with: .menuBar)
        #expect(navigator.page == .menuBar)
        #expect(navigator.history.backPages == [.general])
        #expect(!navigator.history.canGoForward)
        navigator.goBack()
        #expect(navigator.page == .general)
    }

    /// The search picks General while Shortcuts is the chosen page: Back and Forward act as if
    /// the search had not moved.
    @Test func aSearchPickedPageLeavesBackAndForwardAsTheyWere() {
        let navigator = SettingsNavigator(page: .general)
        navigator.page = .shortcuts
        navigator.replacePage(with: .general)
        #expect(navigator.chosenPage == .shortcuts)
        navigator.goBack()
        #expect(navigator.page == .general)
        #expect(navigator.history.forwardPages == [.shortcuts])
        navigator.goForward()
        #expect(navigator.page == .shortcuts)
        #expect(navigator.history.backPages == [.general])
        #expect(!navigator.history.canGoForward)
    }

    /// Back from a search-picked Menu Bar puts the chosen page, not Menu Bar, on the forward list.
    @Test func backFromASearchPickedPageForwardsToTheChosenPage() {
        let navigator = SettingsNavigator(page: .general)
        navigator.page = .shortcuts
        navigator.replacePage(with: .menuBar)
        navigator.goBack()
        #expect(navigator.page == .general)
        #expect(navigator.history.forwardPages == [.shortcuts])
        #expect(!navigator.history.forwardPages.contains(.menuBar))
    }

    /// Clearing the search leaves the search-picked page shown, still outside the history. The
    /// next chosen page records the page chosen before the search.
    @Test func aVisitAfterTheSearchClearsStartsFromTheChosenPage() {
        let navigator = SettingsNavigator(page: .general)
        navigator.page = .shortcuts
        navigator.replacePage(with: .menuBar)
        navigator.page = .snapZones
        #expect(navigator.history.backPages == [.general, .shortcuts])
        // Choosing the chosen page again while a search-picked page shows records nothing.
        navigator.replacePage(with: .menuBar)
        navigator.page = .snapZones
        #expect(navigator.history.backPages == [.general, .shortcuts])
    }

    /// The Saved Layouts count comes from the app's watched catalog, so layouts added or removed
    /// outside Settings, such as by Save Current Layout in the menu, change it.
    @Test func theSavedLayoutsCountFollowsTheWatchedCatalog() throws {
        let fixture = try SavedLayoutActionFixture()
        defer { fixture.close() }
        let model = fixture.model
        model.savedLayoutActions.refresh()
        #expect(SettingsSidebarMarks.count(for: .savedLayouts, model: model) == 1)
        let second = try fixture.files.create(SavedLayoutValidator.encode(
            SavedLayoutDocument(name: "Reading", mode: fixture.document.mode, slots: fixture.document.slots,
                                windows: fixture.document.windows)))
        // The watcher calls refresh when the folder changes.
        model.savedLayoutActions.refresh()
        #expect(SettingsSidebarMarks.count(for: .savedLayouts, model: model) == 2)
        // The page lists a file it cannot read, so the count includes it too.
        let broken = fixture.files.directory.appendingPathComponent("Broken.json")
        try Data("not a layout".utf8).write(to: broken)
        model.savedLayoutActions.refresh()
        #expect(SettingsSidebarMarks.count(for: .savedLayouts, model: model) == 3)
        try FileManager.default.removeItem(at: broken)
        try FileManager.default.removeItem(at: second)
        try FileManager.default.removeItem(at: fixture.url)
        model.savedLayoutActions.refresh()
        #expect(SettingsSidebarMarks.count(for: .savedLayouts, model: model) == nil)
    }

    /// Sidebar headings use Text 2, which reads at 4.5:1 or better on the opaque sidebar and
    /// content colours in both appearances.
    @Test(arguments: [false, true])
    func sidebarHeadingsKeepTheirContrast(dark: Bool) throws {
        let appearance = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
        func components(_ color: Color) -> (r: Double, g: Double, b: Double, a: Double) {
            var value = (r: 0.0, g: 0.0, b: 0.0, a: 0.0)
            appearance.performAsCurrentDrawingAppearance {
                let c = NSColor(color).usingColorSpace(.sRGB)!
                value = (c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent)
            }
            return value
        }
        func luminance(_ c: (r: Double, g: Double, b: Double)) -> Double {
            func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
        }
        let text = components(SettingsColor.text2)
        for background in [SettingsColor.sidebarOpaque, SettingsColor.contentOpaque] {
            let bg = components(background)
            let shown = (r: text.r * text.a + bg.r * (1 - text.a), g: text.g * text.a + bg.g * (1 - text.a),
                         b: text.b * text.a + bg.b * (1 - text.a))
            let lighter = max(luminance(shown), luminance((bg.r, bg.g, bg.b)))
            let darker = min(luminance(shown), luminance((bg.r, bg.g, bg.b)))
            let ratio = (lighter + 0.05) / (darker + 0.05)
            print("CONTRAST \(dark ? "dark" : "light") \(ratio)")
            #expect(ratio >= 4.5, "Text 2 contrast \(ratio)")
        }
    }

    @Test func choosingTheShownPageAgainRecordsNothing() {
        let navigator = SettingsNavigator(page: .general)
        navigator.page = .general
        #expect(!navigator.history.canGoBack)
        var history = SettingsPageHistory()
        history.visit(from: .layoutWheel, to: .layoutWheel)
        #expect(history == SettingsPageHistory())
    }

    @Test func theBackListKeepsOnlyTheMostRecentPages() {
        var history = SettingsPageHistory()
        let pages = SettingsDestination.allCases
        for step in 0 ..< SettingsPageHistory.limit + 10 {
            history.visit(from: pages[step % pages.count], to: pages[(step + 1) % pages.count])
        }
        #expect(history.backPages.count == SettingsPageHistory.limit)
        // The oldest visits are dropped; the last one is the page before the current one.
        #expect(history.backPages.last == pages[(SettingsPageHistory.limit + 9) % pages.count])
    }

    @Test func theVersionLineShowsTheVersionAndTheTooltipAddsTheBuild() {
        #expect(SettingsVersionFooter.label(version: "0.7.2", build: "24")
            == .init(text: "v0.7.2", tooltip: "Version 0.7.2 (24)"))
        #expect(SettingsVersionFooter.label(version: " 0.7.2\n", build: nil)
            == .init(text: "v0.7.2", tooltip: "Version 0.7.2"))
        #expect(SettingsVersionFooter.label(version: "0.7.2", build: "  ")
            == .init(text: "v0.7.2", tooltip: "Version 0.7.2"))
        #expect(SettingsVersionFooter.label(version: nil, build: "24") == nil)
        #expect(SettingsVersionFooter.label(version: "", build: "24") == nil)
    }

    @Test func theVersionLineReadsTheBundle() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "VersionFooter-\(UUID().uuidString).bundle")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory.appending(path: "Contents"), withIntermediateDirectories: true)
        let info: NSDictionary = ["CFBundleShortVersionString": "0.7.2", "CFBundleVersion": "24",
                                  "CFBundleIdentifier": "test.version-footer.\(UUID().uuidString)"]
        #expect(info.write(to: directory.appending(path: "Contents/Info.plist"), atomically: true))
        let bundle = try #require(Bundle(url: directory))
        #expect(SettingsVersionFooter(bundle: bundle).label == .init(text: "v0.7.2", tooltip: "Version 0.7.2 (24)"))
    }

    @Test func aTitleBarDoubleClickFollowsTheSystemPreference() {
        #expect(TitleBarDoubleClickAction.action(preference: "Maximize", legacyMinimize: false) == .zoom)
        #expect(TitleBarDoubleClickAction.action(preference: "Fill", legacyMinimize: false) == .zoom)
        #expect(TitleBarDoubleClickAction.action(preference: "Minimize", legacyMinimize: false) == .minimize)
        #expect(TitleBarDoubleClickAction.action(preference: "None", legacyMinimize: true) == .none)
        #expect(TitleBarDoubleClickAction.action(preference: nil, legacyMinimize: false) == .zoom)
        #expect(TitleBarDoubleClickAction.action(preference: nil, legacyMinimize: true) == .minimize)
    }

    @Test func sidebarCountsNameWhatTheyCount() {
        #expect(SettingsSidebarRow.countDescription(1, for: .savedLayouts) == "1 layout")
        #expect(SettingsSidebarRow.countDescription(5, for: .savedLayouts) == "5 layouts")
        #expect(SettingsSidebarRow.countDescription(1, for: .applicationRules) == "1 rule")
        #expect(SettingsSidebarRow.countDescription(3, for: .applicationRules) == "3 rules")
    }

    @Test func onlySavedLayoutsAndPerAppRulesShowACount() {
        for destination in SettingsDestination.allCases {
            let count = SettingsSidebarMarks.count(for: destination, layouts: 5, rules: 3)
            switch destination {
            case .savedLayouts: #expect(count == 5)
            case .applicationRules: #expect(count == 3)
            default: #expect(count == nil)
            }
        }
        // Zero shows no number.
        #expect(SettingsSidebarMarks.count(for: .savedLayouts, layouts: 0, rules: 3) == nil)
        #expect(SettingsSidebarMarks.count(for: .applicationRules, layouts: 5, rules: 0) == nil)
    }

    @Test func onlyGeneralShowsAStateDotAndAMissingPermissionComesFirst() {
        #expect(SettingsSidebarMarks.state(for: .general, hasAccessibility: true, availableUpdate: nil) == nil)
        #expect(SettingsSidebarMarks.state(for: .general, hasAccessibility: true, availableUpdate: "0.7.3")
            == .update(version: "0.7.3"))
        #expect(SettingsSidebarMarks.state(for: .general, hasAccessibility: false, availableUpdate: "0.7.3")
            == .problem("Accessibility access needed"))
        for destination in SettingsDestination.allCases where destination != .general {
            #expect(SettingsSidebarMarks.state(for: destination, hasAccessibility: false, availableUpdate: "0.7.3") == nil)
        }
    }

    @Test func theUpdateDotNamesTheVersion() {
        #expect(SidebarStateDot.State.update(version: "0.7.3").explanation == "Update available, version 0.7.3")
        #expect(SidebarStateDot.State.problem("Accessibility access needed").explanation == "Accessibility access needed")
    }
}
