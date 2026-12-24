import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

/// The back and forward history of the Settings shell, and the sidebar's version line.
@MainActor @Suite(.appTestApplication) struct SettingsPageHistoryTests {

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

    @Test func aTitleBarDoubleClickFollowsTheSystemPreference() {
        #expect(TitleBarDoubleClickAction.action(preference: "Maximize", legacyMinimize: false) == .zoom)
        #expect(TitleBarDoubleClickAction.action(preference: "Fill", legacyMinimize: false) == .zoom)
        #expect(TitleBarDoubleClickAction.action(preference: "Minimize", legacyMinimize: false) == .minimize)
        #expect(TitleBarDoubleClickAction.action(preference: "None", legacyMinimize: true) == .none)
        #expect(TitleBarDoubleClickAction.action(preference: nil, legacyMinimize: false) == .zoom)
        #expect(TitleBarDoubleClickAction.action(preference: nil, legacyMinimize: true) == .minimize)
    }

}
