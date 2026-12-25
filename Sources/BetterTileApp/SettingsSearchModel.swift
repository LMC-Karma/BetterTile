// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Observation

/// The state of the Settings search: the typed text, what it finds, and what the page shows for it.
///
/// Results and the marks on the shown page follow every keystroke. Everything that moves waits for a pause in
/// typing: the page, an opened tab or section, scrolling, and the empty state. The last results stay until that
/// state shows, because a wrong letter is often corrected at once. After the pause the page is always
/// the page of the selected result, so the same text ends on the same page. Clearing the text removes the marks
/// and closes what the search opened, unless the person chose a result. The page stays.
@MainActor @Observable final class SettingsSearchModel {
    struct Result: Identifiable, Equatable {
        var key: SettingsSearchKey
        /// The title of the group on the page. Nil for a page, a group and a group without a title.
        var place: String?
        var titleRanges: [Range<String.Index>]

        var id: SettingsSearchKey { key }
    }

    /// The results on one page.
    struct Section: Identifiable, Equatable {
        var page: SettingsDestination
        /// Set when the page itself matches.
        var pageResult: Result?
        var results: [Result]

        var id: SettingsDestination { page }
    }

    enum Mark: Equatable { case none, match, receded }

    /// The control that a result points at, once it shows.
    struct Landing: Equatable {
        var key: SettingsSearchKey
        var number: Int
        /// True for a chosen result, which gets a brief emphasis. False while the person types.
        var isChosen: Bool
        /// True when the page just came up, or a tab or section on it just opened or closed. Its content then
        /// changes in one step, so it starts at the control instead of scrolling to it.
        var isPlacedAtOnce = false
    }

    /// The pause in typing before the page moves. Longer than the time between two keys of a slow typist.
    static let pause = Duration.milliseconds(500)
    /// How long a chosen setting stays emphasised.
    static let emphasis = Duration.milliseconds(1400)

    var phrase: String {
        didSet { if phrase != oldValue { update() } }
    }

    /// Pages with results, the best result first.
    private(set) var sections: [Section] = []
    /// What looks most like the text when nothing matches.
    private(set) var closest: [Result] = []
    /// The result that Return opens, and whose page shows after a pause.
    private(set) var selection: SettingsSearchKey?
    /// True when nothing matches and typing paused, so the page column shows the empty state.
    private(set) var showsEmptyState = false
    /// What the shown page opens for its results.
    private(set) var openReveals: Set<SettingsSearchReveal> = []
    /// Goes up when the page must open the same things again, because the person closed what hides the result.
    private(set) var openRequest = 0
    /// True after the person chose a result: what it opened then stays open.
    private(set) var keepsReveals = false
    /// The sheet a chosen result needs. The page that owns the sheet opens it and calls `sheetOpened`.
    private(set) var sheet: SettingsSearchReveal?
    private(set) var landing: Landing?

    private var kind = SearchResults.Kind.blank
    /// The text behind the shown results. After a wrong letter it is shorter than `phrase`.
    private var foundPhrase = ""
    /// True once the page followed the current search.
    private var hasSettled = false
    /// True while the results of an earlier text stay, because the typed one finds nothing.
    private var isOutdated = false
    private var matches: [SettingsSearchKey: [Range<String.Index>]] = [:]
    /// Visible controls that stand in for hidden results.
    private var standIns: Set<SettingsSearchKey> = []
    private var matchedGroups: Set<SettingsSearchKey> = []

    @ObservationIgnored let navigator: SettingsNavigator
    @ObservationIgnored private let clock: BetterTileClock
    @ObservationIgnored private var ranked: [SettingsSearchKey] = []
    @ObservationIgnored private var mounted: [SettingsSearchKey: Int] = [:]
    @ObservationIgnored private var settling: Task<Void, Never>?
    @ObservationIgnored private var landingTask: Task<Void, Never>?
    @ObservationIgnored private var refreshesStandIns = false
    @ObservationIgnored private var landings = 0
    /// The page the search moved to by itself, until `pageChanged` reports it.
    @ObservationIgnored private var ownMove: SettingsDestination?
    /// Where a result can land that needs nothing opened, the best place first. Set until the page came up.
    @ObservationIgnored private var awaited: [SettingsSearchKey] = []

    init(navigator: SettingsNavigator, phrase: String = "", clock: BetterTileClock = .live) {
        self.navigator = navigator
        self.phrase = phrase
        self.clock = clock
        guard !phrase.isEmpty else { return }
        find()
        settle()
        // The view starts on this page, so it reports no change.
        ownMove = nil
    }

    // MARK: - Results

    /// True when the sidebar lists results instead of pages.
    var showsResults: Bool { kind == .matches }
    var isBlank: Bool { kind == .blank }
    var nothingMatches: Bool { kind == .closest }

    /// The results in the order the sidebar shows them.
    var visibleOrder: [SettingsSearchKey] {
        nothingMatches ? closest.map(\.key) : sections.flatMap { ($0.pageResult.map { [$0.key] } ?? []) + $0.results.map(\.key) }
    }

    /// True when `page` can stay while the current text is searched.
    func finds(_ page: SettingsDestination) -> Bool { kind == .blank || sections.contains { $0.page == page } }

    private func update() {
        keepsReveals = false
        find(keepsResults: true)
        if kind != .closest { showsEmptyState = false }
        if kind == .blank {
            settling?.cancel()
            stopLanding()
            hasSettled = false
            openReveals = []
        } else {
            settleAfterPause()
        }
    }

    private func settleAfterPause() {
        settling?.cancel()
        settling = Task { [weak self, clock] in
            try? await clock.sleep(for: Self.pause)
            guard !Task.isCancelled else { return }
            self?.settle()
        }
    }

    /// - Parameter keepsResults: True to keep the last results while the text finds nothing.
    private func find(keepsResults: Bool = false) {
        let found = SettingsSearchIndex.index.results(for: phrase)
        isOutdated = keepsResults && kind == .matches && found.kind == .closest
        if isOutdated { return }
        foundPhrase = phrase
        kind = found.kind
        let hits = found.hits.map { (entry: SettingsSearchIndex.entries[$0.entry], ranges: $0.titleRanges) }
        let results = hits.map { hit in
            Result(key: hit.entry.key, place: hit.entry.key.kind == .setting ? hit.entry.group.flatMap { name in
                let key = SettingsSearchKey(page: hit.entry.page, kind: .group, title: name)
                return SettingsSearchIndex.untitledGroups.contains(key) ? nil : name
            } : nil, titleRanges: hit.ranges)
        }
        if kind == .matches {
            closest = []
            ranked = results.map(\.key)
            var pages: [SettingsDestination] = []
            for key in ranked where !pages.contains(key.page) { pages.append(key.page) }
            sections = pages.map { page in
                let own = results.filter { $0.key.page == page }
                return Section(page: page, pageResult: own.first { $0.key.kind == .page }, results: own.filter { $0.key.kind != .page })
            }
            matches = Dictionary(uniqueKeysWithValues: results.map { ($0.key, $0.titleRanges) })
        } else {
            closest = results
            ranked = []
            sections = []
            matches = [:]
        }
        selection = ranked.first
        refreshStandIns()
    }

    // MARK: - The page

    /// One typed letter matches half of everything, so the marks wait for the second letter or the pause.
    private var marksPages: Bool {
        kind == .matches && (hasSettled || foundPhrase.trimmingCharacters(in: .whitespaces).count > 1)
    }

    private func settle() {
        if isOutdated { find() }
        hasSettled = true
        showsEmptyState = kind == .closest
        guard kind == .matches, let entry = selection.flatMap({ SettingsSearchIndex.byKey[$0] }) else { return }
        // A move made by the search is not a visit, so Back skips it.
        let moves = navigator.page != entry.page
        if moves {
            ownMove = entry.page
            navigator.replacePage(with: entry.page)
        }
        let changes = openWhatHides(entry)
        land(on: entry, isChosen: false, isPlacedAtOnce: moves || changes)
    }

    /// Opens what hides `selected` and the other results on its page. Returns what `open` returns.
    private func openWhatHides(_ selected: SettingsSearchEntry) -> Bool {
        let others = ranked.compactMap { $0.page == selected.page ? SettingsSearchIndex.byKey[$0] : nil }
        var open: Set<SettingsSearchReveal> = []
        for reveal in ([selected] + others).compactMap(\.reveal) where !reveal.isSheet {
            switch reveal {
            // Only one mode shows at a time, so the selected result decides.
            case .mode: if !open.contains(where: { if case .mode = $0 { true } else { false } }) { open.insert(reveal) }
            // A few groups at most: a word such as "left" is in nearly all of them.
            case .shortcutGroup: if open.count < 2 { open.insert(reveal) }
            default: open.insert(reveal)
            }
        }
        return self.open(open, for: selected, and: others)
    }

    /// Opens `reveals` for `selected` and `others`, and closes what only the search had opened. Returns true when
    /// that changes what the page shows: a tab that already shows changes nothing.
    private func open(_ reveals: Set<SettingsSearchReveal>, for selected: SettingsSearchEntry, and others: [SettingsSearchEntry] = []) -> Bool {
        func isHidden(_ entry: SettingsSearchEntry) -> Bool { entry.reveal.map(reveals.contains) == true && !isShown(entry.key) }
        guard openReveals != reveals else {
            guard isHidden(selected) else { return false }
            openRequest += 1
            return true
        }
        let closes = !keepsReveals && !openReveals.isSubset(of: reveals)
        openReveals = reveals
        return closes || ([selected] + others).contains(where: isHidden)
    }

    /// The page changed. After Back or Forward the search goes on with the best result of that page, and ends when
    /// the page has none. The search's own move is reported late, when a new key can already have selected a result
    /// on another page, so it changes nothing.
    func pageChanged(to page: SettingsDestination) {
        defer { ownMove = nil }
        guard page != ownMove else { return }
        guard kind != .blank, selection?.page != page else { return }
        if let best = ranked.first(where: { $0.page == page }) { select(best) } else { phrase = "" }
    }

    func mark(for key: SettingsSearchKey) -> Mark {
        guard marksPages, finds(key.page) else { return .none }
        switch key.kind {
        case .group: return matchedGroups.contains(key) ? .match : .receded
        case .setting, .page: return matches[key] != nil || standIns.contains(key) ? .match : .receded
        }
    }

    /// True while the page fades everything that did not match.
    func dims(_ page: SettingsDestination) -> Bool { marksPages && finds(page) }

    func titleRanges(for key: SettingsSearchKey) -> [Range<String.Index>] {
        marksPages ? matches[key] ?? [] : []
    }

    /// True while the control of a chosen result is emphasised.
    func isChosen(_ key: SettingsSearchKey) -> Bool { landing.map { $0.key == key && $0.isChosen } ?? false }

    // MARK: - Controls on the page

    func appeared(_ key: SettingsSearchKey) {
        mounted[key, default: 0] += 1
        guard mounted[key] == 1 else { return }
        standInsChanged()
        // The controls of a new page appear before it is drawn, so it comes up at the right one of them.
        if awaited.contains(key), let landing, let place = awaited.first(where: isShown), place != landing.key {
            point(at: place, isChosen: landing.isChosen, isPlacedAtOnce: true)
        }
    }

    func disappeared(_ key: SettingsSearchKey) {
        guard let count = mounted[key] else { return }
        mounted[key] = count > 1 ? count - 1 : nil
        if count == 1 { standInsChanged() }
    }

    func isShown(_ key: SettingsSearchKey) -> Bool { mounted[key] != nil }
    var shownKeys: Set<SettingsSearchKey> { Set(mounted.keys) }

    /// Rows appear and leave in batches, so the marks follow once for all of them.
    private func standInsChanged() {
        guard kind == .matches, !refreshesStandIns else { return }
        refreshesStandIns = true
        Task { [weak self] in
            self?.refreshesStandIns = false
            self?.refreshStandIns()
        }
    }

    private func refreshStandIns() {
        var stands: Set<SettingsSearchKey> = []
        var groups: Set<SettingsSearchKey> = []
        for key in ranked {
            guard let entry = SettingsSearchIndex.byKey[key] else { continue }
            var shown = entry
            if mounted[key] == nil, let parent = entry.parents.first(where: { $0.kind != .page && mounted[$0] != nil }),
               let other = SettingsSearchIndex.byKey[parent] {
                stands.insert(parent)
                shown = other
            }
            if let group = shown.groupKey { groups.insert(group) }
        }
        if stands != standIns { standIns = stands }
        if groups != matchedGroups { matchedGroups = groups }
    }

    // MARK: - Choosing

    /// Moves the selection through the results. The first Down after a failed search picks the closest one.
    func moveSelection(_ step: Int) {
        let order = visibleOrder
        guard !order.isEmpty, !isOutdated else { return }
        guard let place = selection.flatMap(order.firstIndex) else { return select(step > 0 ? order[0] : order[order.count - 1]) }
        select(order[min(max(place + step, 0), order.count - 1)])
    }

    private func select(_ key: SettingsSearchKey) {
        guard selection != key else { return }
        selection = key
        keepsReveals = false
        settleAfterPause()
    }

    /// Return opens what the text finds now. When that is nothing, the empty state shows without the pause.
    func openSelection() {
        if isOutdated {
            settling?.cancel()
            settle()
        } else if let selection {
            choose(selection)
        }
    }

    /// Opens a result: its page, then its tab, section or sheet, then the setting itself.
    func choose(_ key: SettingsSearchKey) {
        guard let entry = SettingsSearchIndex.byKey[key] else { return }
        if nothingMatches || isOutdated { phrase = entry.title }
        settling?.cancel()
        hasSettled = true
        selection = key
        showsEmptyState = false
        // The person chose this page, so it is a visit, also when the search already showed it.
        let moves = navigator.page != key.page
        navigator.page = key.page
        keepsReveals = true
        var changes = false
        if let reveal = entry.reveal {
            // A result that shows stays where it is, so nothing on the page opens or closes for it.
            if reveal.isSheet { sheet = reveal } else if !isShown(key) { changes = open([reveal], for: entry) }
        }
        land(on: entry, isChosen: true, isPlacedAtOnce: moves || changes)
    }

    func sheetOpened() { sheet = nil }

    /// Points at the setting once it shows. One that stays hidden gives way to its nearest parent. When nothing
    /// opens for it, there is nothing to wait for, so that parent is the place from the start.
    private func land(on entry: SettingsSearchEntry, isChosen: Bool, isPlacedAtOnce: Bool) {
        stopLanding()
        let chain = [entry.key] + entry.parents
        let opens = entry.reveal.map { !$0.isSheet || isChosen } ?? false
        // New content comes up at the setting. Otherwise the setting is on the page already, or a sheet brings it.
        if isPlacedAtOnce {
            if !opens { awaited = chain.filter { $0.kind != .page } }
            point(at: awaited.first(where: isShown) ?? entry.key, isChosen: isChosen, isPlacedAtOnce: true)
        }
        // A sheet slides in. A tab or section opens in the same step, so its row shows soon after the page does.
        let patience = !opens ? 0 : entry.reveal?.isSheet == true ? 40 : 3
        landingTask = Task { [weak self, clock] in
            var waited = 0
            for step in 0..<80 {
                guard let self, !Task.isCancelled else { return }
                // The title of a page can show before its controls do.
                if chain.contains(where: { $0.kind != .page && isShown($0) }) { waited += 1 }
                if let key = isShown(entry.key) ? entry.key : waited <= patience && step < 40 && opens ? nil
                    : chain.first(where: { isShown($0) && ($0.kind != .page || step >= 5) }) {
                    awaited = []
                    if landing?.key != key { point(at: key, isChosen: isChosen, isPlacedAtOnce: false) }
                    break
                }
                try? await clock.sleep(for: .milliseconds(20))
            }
            try? await clock.sleep(for: Self.emphasis)
            guard !Task.isCancelled else { return }
            self?.stopLanding()
        }
    }

    private func point(at key: SettingsSearchKey, isChosen: Bool, isPlacedAtOnce: Bool) {
        landings += 1
        landing = Landing(key: key, number: landings, isChosen: isChosen, isPlacedAtOnce: isPlacedAtOnce)
    }

    private func stopLanding() {
        landingTask?.cancel()
        awaited = []
        if landing != nil { landing = nil }
    }
}
