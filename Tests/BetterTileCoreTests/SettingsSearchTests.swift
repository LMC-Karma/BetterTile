// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Testing
@testable import BetterTileCore

struct SettingsSearchMatcherTests {
    private static let entries = [
        SearchEntry(title: "General", page: "General"),
        SearchEntry(title: "Launch at login", keywords: ["start automatically"], group: "Startup", page: "General"),
        SearchEntry(title: "Color", keywords: ["tint"], group: "Focus effects", page: "Window Layout"),
        SearchEntry(title: "Dim other windows", group: "Focus effects", page: "Window Layout"),
        SearchEntry(title: "Glass transparency", group: "Appearance", page: "Window Layout"),
        SearchEntry(title: "Outer gap", group: "Gaps", page: "Window Layout"),
        SearchEntry(title: "Café menu", group: "Menu", page: "Menu Bar"),
        SearchEntry(title: "Show menu bar icon", group: "Menu", page: "Menu Bar"),
        SearchEntry(title: "Double-click action", keywords: ["title bar"], group: "Menu", page: "Menu Bar"),
        SearchEntry(title: "Wheel color", group: "Look", page: "Layout Wheel", priority: -5),
    ]
    private static let index = SearchIndex(entries, concepts: [["dim", "darken"], ["gap", "spacing", "margin"]])

    private func titles(_ phrase: String) -> [String] {
        let results = Self.index.results(for: phrase)
        return results.kind == .matches ? results.hits.map { Self.entries[$0.entry].title } : []
    }

    private func marks(_ phrase: String) -> [String] {
        guard let hit = Self.index.results(for: phrase).hits.first else { return [] }
        return hit.titleRanges.map { String(Self.entries[hit.entry].title[$0]) }
    }

    @Test(arguments: [
        ("LAUNCH", "Launch at login"), ("cafe", "Café menu"), ("CAFÉ", "Café menu"),
        ("how do i launch at login", "Launch at login"),
        ("trans", "Glass transparency"), ("transparent", "Glass transparency"),
        ("colour", "Color"), ("tint", "Color"),
        ("darken", "Dim other windows"), ("dimming", "Dim other windows"), ("margins", "Outer gap"),
        ("doubleclick", "Double-click action"), ("double click", "Double-click action"),
        ("general", "General"), ("color wheel", "Wheel color"),
    ]) func findsTheEntry(phrase: String, title: String) {
        #expect(titles(phrase).first == title, "\(phrase): \(titles(phrase))")
    }

    @Test(arguments: ["tranparency", "transparancy", "transparrency", "trasnparency"])
    func forgivesOneTypingErrorInALongWord(phrase: String) {
        #expect(titles(phrase) == ["Glass transparency"])
    }

    @Test func aTitleComesBeforeASynonymAndAPriorityBreaksATie() {
        #expect(titles("color") == ["Color", "Wheel color"])
        let ranked = SearchIndex([
            SearchEntry(title: "Alpha", page: "One", priority: 0),
            SearchEntry(title: "Other", keywords: ["halo"], group: "Two", page: "One"),
            SearchEntry(title: "Halo", group: "Two", page: "One"),
        ], concepts: []).results(for: "halo")
        #expect(ranked.hits.first?.entry == 2)
    }

    @Test func noMatchOffersOnlyWhatLooksAlike() {
        for phrase in ["", "  ", "—!?"] { #expect(Self.index.results(for: phrase) == .blank) }
        for phrase in ["bettertile", "stop", "turn off", "what's", "how do I"] {
            #expect(Self.index.results(for: phrase) == .blank, "“\(phrase)” is the start of a phrase")
        }
        // A small word can also be the start of a longer one.
        #expect(titles("me").contains("Café menu") && titles("not me").isEmpty)
        let near = Self.index.results(for: "trnsprncy")
        #expect(near.kind == .closest)
        #expect(near.hits.map { Self.entries[$0.entry].title } == ["Glass transparency"])
        let nothing = Self.index.results(for: "zzzz")
        #expect(nothing.kind == .closest && nothing.hits.isEmpty)
    }

    @Test func anySmallOrOddTextIsSafe() {
        for phrase in ["the", "⌘", "👩‍👩‍👧", "'", "é", String(repeating: "window ", count: 60), "\u{301}a"] {
            for hit in Self.index.results(for: phrase).hits {
                let title = Self.entries[hit.entry].title
                for range in hit.titleRanges { #expect(!title[range].isEmpty) }
            }
        }
    }
}
