// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Foundation

/// Remembers the bundle identifiers of the apps most recently chosen in an app picker.
/// Stored locally in UserDefaults; nothing else is recorded.
@MainActor final class RecentApplications {
    static let shared = RecentApplications()
    static let defaultsKey = "recentApplicationBundleIdentifiers"
    static let limit = 8

    typealias Lists = (installed: [ApplicationChoice], running: [ApplicationChoice],
                       recent: [ApplicationChoice], captions: [String: String])

    /// What the picker showed last. The next one starts with it instead of an empty list.
    var lastLoaded: Lists = ([], [], [], [:])
    private var hasPrepared = false

    /// The remembered lists in today's Recent order. A Recent app that was removed
    /// leaves them now; the other apps wait for the picker's own scan.
    var startingLists: Lists {
        var lists = lastLoaded
        let choices = ApplicationPickerModel.recentChoices(
            bundleIdentifiers, known: lists.running + lists.installed + lists.recent, lookup: { _ in nil })
        lists.recent = choices.filter(ApplicationCatalog.exists)
        let removed = Set(choices.map(\.id)).subtracting(lists.recent.map(\.id))
        lists.installed.removeAll { removed.contains($0.id) }
        lists.running.removeAll { removed.contains($0.id) }
        return lists
    }

    /// Fills the lists for the first picker, once and off the main thread.
    @discardableResult
    func prepare(installed: @escaping @Sendable () async -> [ApplicationChoice] = { await InstalledApplicationCatalog.shared.applications() },
                 running: @escaping @Sendable () -> [ApplicationChoice] = { ApplicationPicker.runningApplicationChoices() },
                 resolve: @escaping @Sendable (String) -> ApplicationChoice? = { ApplicationPicker.installedApplication($0) }) -> Task<Void, Never>? {
        guard !hasPrepared, lastLoaded.installed.isEmpty else { return nil }
        hasPrepared = true
        let identifiers = bundleIdentifiers
        return Task.detached(priority: .utility) {
            let installed = await installed(), running = running()
            let recent = ApplicationPickerModel.recentChoices(identifiers, known: running + installed, lookup: resolve)
            let captions = ApplicationPickerModel.folderCaptions(for: recent + running + installed)
            await MainActor.run {
                // A picker that opened meanwhile has newer lists.
                if self.lastLoaded.installed.isEmpty { self.lastLoaded = (installed, running, recent, captions) }
            }
        }
    }

    /// Lets go of the lists. The next `prepare` or picker fills them again.
    func releaseLists() {
        lastLoaded = ([], [], [], [:])
        hasPrepared = false
    }

    private let defaults: UserDefaults
    private let key: String
    private let limit: Int

    init(defaults: UserDefaults = .standard, key: String = RecentApplications.defaultsKey, limit: Int = RecentApplications.limit) {
        self.defaults = defaults
        self.key = key
        self.limit = max(0, limit)
    }

    var bundleIdentifiers: [String] {
        sanitize(defaults.object(forKey: key) as? [String] ?? [])
    }

    func record(_ bundleIdentifier: String) {
        let identifier = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty, identifier.count <= 255 else { return }
        defaults.set(sanitize([identifier] + bundleIdentifiers), forKey: key)
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }

    private func sanitize(_ identifiers: [String]) -> [String] {
        var seen: Set<String> = []
        return Array(identifiers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
            !$0.isEmpty && $0.count <= 255 && seen.insert($0).inserted
        }.prefix(limit))
    }
}
