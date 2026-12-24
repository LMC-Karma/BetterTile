// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation
import Observation

enum WindowSwitcherAction: CaseIterable, Sendable {
    case close, minimize
}

/// Keep the desktop and display distinct even when a workspace name
/// contains a separator. Search and VoiceOver still get the full label.
struct WindowDestination: Equatable, Sendable {
    let desktop: String
    let display: String?

    var label: String {
        (display.map { desktop + " · " + $0 } ?? desktop) + " ↗"
    }
}

struct WindowSwitcherRow: Identifiable, Equatable, Sendable {
    let id: WindowID
    let appName: String
    let title: String
    let workspaceLabel: String
    var destination: WindowDestination?
    var canCloseOrMinimize = false

    var displayTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled window" : title
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || appName.localizedStandardContains(query)
            || displayTitle.localizedStandardContains(query) || workspaceLabel.localizedStandardContains(query)
    }
}

/// One shortcut gesture. Supply rows most recent first and a fresh session on each press.
/// On a tap, commit before presenting anything. On hold, call beginBrowsing() and present
/// the view. Repeated shortcuts call move(_:). Release and Return share commit().
@MainActor @Observable
final class WindowSwitcherSession {
    enum Direction { case forward, reverse }

    // The index makes each repeat constant-time. A refresh rebinds by ID
    // and the view scrolls again if the same window moved to a different row.
    struct Selection: Equatable {
        let index: Int
        let row: WindowSwitcherRow
    }

    // Each mounted row observes only its own highlight. Key repeat changes
    // the previous and next rows without invalidating the whole viewport.
    @MainActor @Observable final class Highlight {
        var selected: Bool
        init(selected: Bool) { self.selected = selected }
    }
    @ObservationIgnored private var highlights: [WindowID: Highlight] = [:]

    func highlight(for id: WindowID) -> Highlight {
        if let value = highlights[id] { return value }
        let value = Highlight(selected: selectedID == id)
        highlights[id] = value
        return value
    }

    private var rows: [WindowSwitcherRow]
    var windowCount: Int { rows.count }
    private let focusedID: WindowID?
    private var onFinish: ((WindowID?, TimeInterval?) -> Void)?

    private(set) var results: [WindowSwitcherRow]
    private(set) var selection: Selection?
    var selectedID: WindowID? { selection?.row.id }
    private(set) var query = ""
    private(set) var isBrowsing = false
    var isFinished: Bool { onFinish == nil }

    convenience init(rows: [WindowSwitcherRow], focusedID: WindowID?, direction: Direction = .forward,
                     onFinish: @escaping (WindowID?) -> Void) {
        self.init(rows: rows, focusedID: focusedID, direction: direction) { id, _ in onFinish(id) }
    }

    init(rows: [WindowSwitcherRow], focusedID: WindowID?, direction: Direction = .forward,
         onFinish: @escaping (WindowID?, TimeInterval?) -> Void) {
        let rows = Self.unique(rows)
        self.rows = rows
        self.results = rows
        self.focusedID = focusedID
        self.onFinish = onFinish
        select(direction == .forward
            ? rows.firstIndex { $0.id != focusedID }
            : rows.lastIndex { $0.id != focusedID })
    }

    @ObservationIgnored private var pointerAnchor: CGPoint?

    func beginBrowsing(pointer: CGPoint? = nil) {
        guard !isFinished else { return }
        if let pointer { pointerAnchor = pointer }
        isBrowsing = true
    }

    /// The panel can appear or scroll underneath a stationary pointer. Only
    /// deliberate movement hands the keyboard highlight back to the mouse.
    func point(to id: WindowID, at location: CGPoint) {
        guard !isFinished, isBrowsing else { return }
        if let anchor = pointerAnchor {
            let dx = location.x - anchor.x, dy = location.y - anchor.y
            guard dx * dx + dy * dy >= 4 else { return }
        }
        pointerAnchor = location
        guard selectedID != id, let index = results.firstIndex(where: { $0.id == id }) else { return }
        select(index)
    }

    func move(_ direction: Direction, pointer: CGPoint? = nil) {
        let count = results.count
        guard !isFinished, count > 0 else { return }
        if let pointer { pointerAnchor = pointer }
        if !isBrowsing { isBrowsing = true }
        switch direction {
        case .forward: select(((selection?.index ?? -1) + 1) % count)
        case .reverse: select(((selection?.index ?? 0) + count - 1) % count)
        }
    }

    /// Tab always cycles one window. Vertical arrows stay in their column
    /// when possible, including the shorter last row of a grid.
    func moveRow(_ direction: Direction, columns: Int) {
        guard columns > 1, let index = selection?.index else { move(direction); return }
        guard !isFinished, !results.isEmpty else { return }
        let last = results.count - 1
        let row = index / columns
        let end = last / columns
        let next = direction == .forward ? (row == end ? 0 : row + 1) : (row == 0 ? end : row - 1)
        select(min(last, next * columns + index % columns))
    }

    func search(_ text: String) {
        guard !isFinished, query != text else { return }
        beginBrowsing()
        query = text
        filterRows()
        select(results.indices.first)
    }

    /// Only explicit input can pick a replacement. A disappearing row can also
    /// be a renamed window that no longer matches the current search.
    func updateRows(_ rows: [WindowSwitcherRow]) {
        guard !isFinished else { return }
        self.rows = Self.unique(rows)
        filterRows()
        if let selectedID {
            select(results.firstIndex { $0.id == selectedID })
        }
        let valid = Set(self.rows.map(\.id))
        highlights = highlights.filter { valid.contains($0.key) }
    }

    private func select(_ index: Int?) {
        let old = selectedID
        selection = index.map { Selection(index: $0, row: results[$0]) }
        if selectedID != old {
            if let old { highlights[old]?.selected = false }
            if let selectedID { highlights[selectedID]?.selected = true }
        }
    }

    /// Both actions belong to the clicked window, even when the keyboard
    /// highlight is elsewhere. Releasing the modifier must not select a row.
    func dismissForWindowAction(_ id: WindowID) -> Bool {
        guard isBrowsing, !isFinished, results.contains(where: { $0.id == id && $0.canCloseOrMinimize }) else { return false }
        finish(nil)
        return true
    }

    /// A held shortcut carries the release time through panel teardown.
    /// A click or Return starts a new request at the point of selection.
    func commit(since: TimeInterval? = nil) { finish(selectedID, since: since) }
    func choose(_ id: WindowID) { finish(id) }
    func cancel() { finish(nil) }

    private func finish(_ id: WindowID?, since: TimeInterval? = nil) {
        guard let onFinish else { return }
        self.onFinish = nil
        isBrowsing = false
        guard let id, id != focusedID, results.contains(where: { $0.id == id }) else {
            onFinish(nil, nil)
            return
        }
        onFinish(id, since)
    }

    private func filterRows() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        results = term.isEmpty ? rows : rows.filter { $0.matches(term) }
    }

    private static func unique(_ rows: [WindowSwitcherRow]) -> [WindowSwitcherRow] {
        var seen = Set<WindowID>()
        return rows.filter { seen.insert($0.id).inserted }
    }
}
