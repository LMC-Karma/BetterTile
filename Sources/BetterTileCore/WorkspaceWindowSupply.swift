// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

/// One saved desktop with windows.
public struct WorkspaceRestoreTarget: Equatable, Sendable {
    public let id: WorkspaceID
    public let desktop: SavedLayoutDesktop
    public let capture: SavedLayoutDocument
    /// See `WorkspaceContinuityRecovery.automaticFloats`.
    public let automaticFloats: Set<String>?

    public init(id: WorkspaceID, desktop: SavedLayoutDesktop, capture: SavedLayoutDocument, automaticFloats: Set<String>? = nil) {
        self.id = id
        self.desktop = desktop
        self.capture = capture
        self.automaticFloats = automaticFloats
    }
}

/// The open windows of the saved apps, and where a saved desktop can get the
/// ones that it misses. It never takes a window that another saved desktop
/// needs. Bundle identifiers are lowercase here.
public struct WorkspaceWindowSupply: Equatable, Sendable {
    public struct Window: Equatable, Sendable {
        public let id: WindowID
        public let app: String
        public let desktop: SavedLayoutDesktop
        public let isMinimized: Bool
        /// Where this window was saved, if that is known.
        public let home: SavedLayoutDesktop?

        public init(id: WindowID, app: String, desktop: SavedLayoutDesktop, isMinimized: Bool = false, home: SavedLayoutDesktop? = nil) {
            self.id = id
            self.app = app.lowercased()
            self.desktop = desktop
            self.isMinimized = isMinimized
            self.home = home
        }
    }

    /// The last used window comes first.
    public let windows: [Window]
    /// The saved windows of each app on each desktop.
    public let needs: [SavedLayoutDesktop: [String: Int]]

    public init(windows: [Window], needs: [SavedLayoutDesktop: [String: Int]]) {
        self.windows = windows
        self.needs = needs
    }

    public static func needs(of targets: [WorkspaceRestoreTarget]) -> [SavedLayoutDesktop: [String: Int]] {
        targets.reduce(into: [:]) { needs, target in
            for case let .app(app)? in target.capture.slots.map(\.prefer.first) {
                needs[target.desktop, default: [:]][app.lowercased(), default: 0] += 1
            }
        }
    }

    public func open(_ app: String, on desktop: SavedLayoutDesktop) -> [Window] {
        windows.filter { $0.app == app && $0.desktop == desktop && !$0.isMinimized }
    }

    /// The saved desktop that each window counts for. A window counts where it was saved, also when it
    /// stands elsewhere, so that two windows of one app do not take each other's place. Then a window
    /// counts where it stands. No desktop gets more than it needs, and the others are free.
    /// - Parameter tried: Windows that do not come. An open one counts where it stands.
    private func owners(except tried: Set<WindowID>) -> [WindowID: SavedLayoutDesktop] {
        var left = needs, owners: [WindowID: SavedLayoutDesktop] = [:]
        func count(_ choices: [Window], for desktop: (Window) -> SavedLayoutDesktop?) {
            for window in choices where owners[window.id] == nil {
                guard let desktop = desktop(window), let more = left[desktop]?[window.app], more > 0 else { continue }
                owners[window.id] = desktop
                left[desktop]?[window.app] = more - 1
            }
        }
        let open = windows.filter { !$0.isMinimized }, coming = windows.filter { !tried.contains($0.id) }
        count(open.filter { $0.home == $0.desktop }) { $0.desktop }
        count(open.filter { tried.contains($0.id) }) { $0.desktop }
        count(coming) { $0.home }
        count(open) { $0.desktop }
        count(coming) { $0.desktop }
        return owners
    }

    /// The apps with too few of their windows here, in a stable order.
    /// - Parameter tried: Windows that do not come.
    public func missing(on desktop: SavedLayoutDesktop, except tried: Set<WindowID> = []) -> [String] {
        shortage(on: desktop, except: tried).keys.sorted()
    }

    /// How many windows of each app a desktop misses.
    public func shortage(on desktop: SavedLayoutDesktop, except tried: Set<WindowID> = []) -> [String: Int] {
        let owners = owners(except: tried)
        return (needs[desktop] ?? [:]).reduce(into: [:]) { left, need in
            let missing = need.value - open(need.key, on: desktop).count { owners[$0.id] == desktop }
            if missing > 0 { left[need.key] = missing }
        }
    }

    /// The apps with fewer windows than all saved desktops need together.
    public var short: [String] {
        let total = needs.values.reduce(into: [:]) { $0.merge($1, uniquingKeysWith: +) }
        return total.filter { app, count in windows.filter { $0.app == app }.count < count }.keys.sorted()
    }

    /// Recheck a chosen window without changing the choice just because it came to the front.
    public func canSpare(_ id: WindowID, for desktop: SavedLayoutDesktop, except tried: Set<WindowID> = []) -> Bool {
        guard !tried.contains(id), let chosen = windows.first(where: { $0.id == id }) else { return false }
        let owners = owners(except: tried)
        guard let owner = owners[id], owner != desktop else { return true }
        // Taking a window out of the Dock can give it focus. With no known home, it
        // can trade places with an unassigned open window on the same desktop.
        guard chosen.home == nil, chosen.desktop == owner else { return false }
        return windows.contains { $0.app == chosen.app && $0.desktop == owner && !$0.isMinimized && owners[$0.id] == nil }
    }

    /// The best window to bring: the one that was saved here, then a free one. The nearest comes first:
    /// minimized on this desktop, then on a saved desktop, another desktop or another display.
    /// A free window that is where it was saved comes last.
    public func source(of app: String, for desktop: SavedLayoutDesktop, except tried: Set<WindowID> = []) -> Window? {
        let owners = owners(except: tried)
        func rank(_ place: SavedLayoutDesktop) -> Int {
            place == desktop ? -1 : (place.displayID == desktop.displayID ? 0 : 2) + (needs[place] == nil ? 1 : 0)
        }
        // A minimized window leaves the smallest gap, then the one that was used least.
        let choices = windows.enumerated().filter { _, window in
            window.app == app && !tried.contains(window.id) && (window.desktop != desktop || window.isMinimized)
        }.sorted { one, other in
            func key(_ index: Int, _ window: Window) -> (Int, DisplayID, NativeSpaceID, Int) {
                (rank(window.desktop), window.desktop.displayID, window.desktop.spaceID, window.isMinimized ? index - windows.count : -index + windows.count)
            }
            return key(one.offset, one.element) < key(other.offset, other.element)
        }.map(\.element)
        let own = choices.filter { owners[$0.id] == desktop }, free = choices.filter { owners[$0.id] == nil }
        return own.first { $0.home == desktop } ?? own.first
            ?? free.first { $0.desktop == desktop || $0.home == desktop } ?? free.first { $0.home != $0.desktop } ?? free.first
    }
}
