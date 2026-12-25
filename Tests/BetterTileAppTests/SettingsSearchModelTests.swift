// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp

/// When the page follows the search, on a clock the test moves.
@MainActor struct SettingsSearchModelTests {
    /// A person at the search field. The page tells the search when it changes, as the Settings window does.
    @MainActor private final class Typist {
        let clock = ManualClock()
        let navigator: SettingsNavigator
        let search: SettingsSearchModel
        private(set) var moves: [SettingsDestination] = []

        init(on page: SettingsDestination) {
            navigator = SettingsNavigator(page: page)
            search = SettingsSearchModel(navigator: navigator, clock: clock.clock)
        }

        /// Types `text` with `gap` after each key, then waits for the pause.
        func type(_ text: String, every gap: Duration) async {
            for letter in text {
                search.phrase.append(letter)
                await wait(gap)
            }
            await wait(SettingsSearchModel.pause)
        }

        func wait(_ duration: Duration, reportsMove: Bool = true) async {
            // The task behind the last key must reach its sleep before time moves.
            for _ in 0..<5 { await Task.yield() }
            let before = navigator.page
            clock.advance(by: duration)
            while clock.returningSleepCount > 0 { await Task.yield() }
            for _ in 0..<5 { await Task.yield() }
            if reportsMove, navigator.page != before {
                moves.append(navigator.page)
                search.pageChanged(to: navigator.page)
            }
        }
    }

    @Test(arguments: ["hide icon", "second monitor", "g"])
    func theSameTextEndsOnTheSamePage(text: String) async throws {
        var ends: Set<SettingsDestination> = []
        // The page of a result, a page with other results, and one with none.
        for start in [SettingsDestination.menuBar, .windowLayout, .applicationRules] {
            for gap in [150, 250, 700] {
                let typist = Typist(on: start)
                await typist.type(text, every: .milliseconds(gap))
                let selected = try #require(typist.search.selection)
                #expect(typist.navigator.page == selected.page, "“\(text)” from \(start) at \(gap) ms")
                ends.insert(typist.navigator.page)
                if .milliseconds(gap) < SettingsSearchModel.pause {
                    #expect(typist.moves == (start == selected.page ? [] : [selected.page]), "“\(text)” from \(start) at \(gap) ms")
                }
                // Also after stops on the way, Back leads to nothing the person did not choose.
                #expect(typist.navigator.chosenPage == start && !typist.navigator.history.canGoBack)
            }
        }
        #expect(ends.count == 1)
    }

    @Test func nothingMovesBeforeThePause() async {
        let typist = Typist(on: .general)
        for letter in "tab bar" {
            typist.search.phrase.append(letter)
            await typist.wait(SettingsSearchModel.pause - .milliseconds(10))
            #expect(typist.moves.isEmpty && typist.search.openReveals.isEmpty && typist.search.landing == nil)
            #expect(typist.search.showsResults, "The list follows every key")
        }
        await typist.wait(.milliseconds(10))
        #expect(typist.moves == [.windowLayout] && typist.search.openReveals == [.mode(.tabbed)])
    }

    @Test func returnOpensAResultAtOnce() async {
        let typist = Typist(on: .general)
        typist.search.phrase = "halo"
        typist.search.openSelection()
        #expect(typist.navigator.page == .windowLayout && typist.search.landing?.isChosen == true)
        // The person chose this page, so Back returns.
        #expect(typist.navigator.history.canGoBack)
    }

    /// One wrong letter is often corrected at once, so the list and the marks wait for the pause with the empty state.
    @Test func theLastResultsStayUntilThePauseAfterAWrongLetter() async throws {
        let typist = Typist(on: .windowLayout)
        await typist.type("halo", every: .milliseconds(150))
        let search = typist.search, order = search.visibleOrder, key = try #require(search.selection)
        for letter in "qz" {
            search.phrase.append(letter)
            #expect(search.visibleOrder == order && search.showsResults && search.mark(for: key) == .match)
            await typist.wait(SettingsSearchModel.pause - .milliseconds(10))
            #expect(search.showsResults && !search.showsEmptyState)
        }
        await typist.wait(.milliseconds(10))
        #expect(search.nothingMatches && search.showsEmptyState && search.selection == nil && search.mark(for: key) == .none)

        search.phrase = "halo"
        #expect(search.showsResults && !search.showsEmptyState && search.visibleOrder == order)
        search.phrase = "haloqz"
        search.phrase = ""
        #expect(search.isBlank && search.sections.isEmpty && search.mark(for: key) == .none)
    }

    /// Return asks for what the field says now, and that finds nothing.
    @Test func returnAfterAWrongLetterOpensNothing() async throws {
        let typist = Typist(on: .general)
        typist.search.phrase = "halo"
        typist.search.phrase = "haloqz"
        typist.search.moveSelection(1)
        typist.search.openSelection()
        #expect(typist.navigator.page == .general && typist.search.landing == nil && typist.search.showsEmptyState)

        // A click means the result the person sees.
        typist.search.phrase = "halo"
        let key = try #require(typist.search.selection)
        typist.search.phrase = "haloqz"
        typist.search.choose(key)
        #expect(typist.navigator.page == .windowLayout && typist.search.landing?.key == key && typist.search.phrase == "Halo")
    }

    @Test func thePageFollowsTheArrowsAfterThePause() async throws {
        let typist = Typist(on: .general)
        await typist.type("icon", every: .milliseconds(150))
        let other = try #require(typist.search.visibleOrder.first { $0.page != typist.navigator.page })
        while typist.search.selection != other { typist.search.moveSelection(1) }
        #expect(typist.navigator.page != other.page)
        await typist.wait(SettingsSearchModel.pause)
        #expect(typist.navigator.page == other.page && !typist.navigator.history.canGoBack)
    }

    /// SwiftUI reports the search's own move in a later update, and a key can arrive before it.
    @Test func aKeyBeforeTheReportOfTheSearchsOwnMoveKeepsTheText() async throws {
        let typist = Typist(on: .general)
        typist.search.phrase = "halo"
        await typist.wait(SettingsSearchModel.pause, reportsMove: false)
        try #require(typist.navigator.page == .windowLayout)
        typist.search.phrase = "top left sixth"
        let selected = try #require(typist.search.selection)
        try #require(selected.page != .windowLayout)
        typist.search.pageChanged(to: .windowLayout)
        #expect(typist.search.phrase == "top left sixth" && typist.search.selection == selected)
        await typist.wait(SettingsSearchModel.pause)
        #expect(typist.navigator.page == selected.page)
        // Only that one report is the search's own.
        typist.search.pageChanged(to: .windowLayout)
        #expect(typist.search.phrase.isEmpty)
    }

    /// Back can show another page that has results. The selection follows it, so the search does not pull it away.
    @Test func backMovesTheSelectionToThePageItShows() async throws {
        let typist = Typist(on: .menuBar)
        typist.navigator.page = .shortcuts
        await typist.type("icon", every: .milliseconds(150))
        try #require(typist.navigator.page != .menuBar)
        typist.navigator.goBack()
        typist.search.pageChanged(to: .menuBar)
        #expect(typist.search.selection?.page == .menuBar)
        await typist.wait(SettingsSearchModel.pause)
        #expect(typist.navigator.page == .menuBar && typist.search.phrase == "icon")
    }
}
