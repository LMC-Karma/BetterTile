// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation
import Observation

/// `Command Settings.json`, beside `configuration.json`. An older BetterTile
/// rewrites that file without the newer commands, so both are saved together:
/// this file with the old and new mirror, then `configuration.json`, then this
/// file without the old mirror. A stop at any point is repaired at launch.
@MainActor @Observable final class CommandSettingsStore {
    static let maximumBytes = 256 * 1024
    let url: URL
    private(set) var settings: CommandSettings
    /// The file cannot be read or is from a newer version. It is never
    /// written in this session, and the app runs on `configuration.json`.
    private(set) var loadProblem: String?
    /// The last save failed.
    private(set) var message: String?
    /// Shown in Settings while saves of this file do not work.
    var problem: String? { loadProblem ?? message }
    @ObservationIgnored private var baseline: Data?
    @ObservationIgnored private var saved: CommandSettings?
    /// The preset for the wheel in `configuration.json` before the first save.
    @ObservationIgnored private let firstPreset: UUID
    /// `configuration.json` failed to load, so the app runs on defaults that
    /// must not reach the presets.
    @ObservationIgnored private let isReadOnly: Bool

    enum Configuration { case loaded, missing, unreadable }

    /// Merges into `configuration` what only this file holds. `needsSave` is
    /// true when `configuration.json` must be written again.
    init(url: URL, configuration: inout BetterTileConfiguration, state: Configuration, needsSave: inout Bool) {
        self.url = url
        isReadOnly = state == .unreadable
        let first = CommandSettings(configuration)
        (settings, firstPreset) = (first, first.activePreset)
        do {
            guard let bytes = try read() else { return }
            let decoded = try CommandSettings.decode(bytes)
            (baseline, saved, settings) = (bytes, decoded, decoded)
        } catch {
            let isNewer = error as? CommandSettings.FileError == .newer
            loadProblem = "\(url.lastPathComponent) \(isNewer ? "is from a newer BetterTile" : "could not be read"), "
                + "so Layout Wheel presets, command shortcuts and some menu bar panel settings are not available. BetterTile did not change the file. "
                + (isNewer ? "Update BetterTile, or move \(url.path)" : "Fix or move \(url.path)")
                + ", then quit and reopen BetterTile."
            return
        }
        switch state {
        case .loaded: needsSave = settings.merge(&configuration)
        case .missing: settings.restore(&configuration); needsSave = true
        case .unreadable: break
        }
        // Only after the merge: an older build never had these. They are
        // written with the next save.
        settings.addBuiltIns()
    }

    static let tooManyPresets = "There are too many Layout Wheel presets to save. Delete one."

    /// Whether the file can hold these settings. During a save it also holds
    /// a second mirror, and later edits need some space.
    func hasRoom(for settings: CommandSettings) -> Bool {
        (try? settings.encoded()).map { $0.count <= Self.maximumBytes - 32 * 1024 } ?? false
    }

    var canSave: Bool { loadProblem == nil && !isReadOnly }

    /// Changes the presets, shortcuts or panel items in memory. The model saves.
    func update(_ change: (inout CommandSettings) -> Void) {
        guard canSave else { return }
        change(&settings)
    }

    /// The write before `configuration.json`. Returns what that file may hold:
    /// all of `configuration`, or, when this file was not written, the wheel
    /// and panel that it holds now. Otherwise the next launch would take the
    /// new wheel for an edit of the old preset, and an edit of an older version
    /// would be gone. `isComplete` is false when the save must be tried again.
    func beginSave(_ configuration: BetterTileConfiguration, over store: ConfigurationStore)
        -> (configuration: BetterTileConfiguration, isComplete: Bool) {
        guard canSave else { return (configuration, true) }
        settings.beginSave(configuration)
        do {
            try write()
            message = nil
            return (configuration, true)
        } catch {
            message = "Some Layout Wheel presets, command shortcuts and menu bar panel settings are not saved. "
                + error.localizedDescription
        }
        var allowed = configuration
        // `load` answers a missing file with defaults, which are nobody's edit.
        let stored = FileManager.default.fileExists(atPath: store.fileURL.path) ? try? store.load() : nil
        guard FileManager.default.fileExists(atPath: url.path) else {
            // The next launch compares nothing, so an edit of the same preset is
            // safe. Another preset would replace the only copy of the old wheel.
            if let stored, settings.activePreset != saved?.activePreset ?? firstPreset {
                allowed.layoutWheel = configuration.layoutWheel.withContents(of: stored.layoutWheel)
            }
            return (allowed, false)
        }
        if let stored {
            allowed.layoutWheel = configuration.layoutWheel.withContents(of: stored.layoutWheel)
            allowed.menuBarActions = stored.menuBarActions
        } else if let mirror = saved?.mirror {
            allowed.layoutWheel = configuration.layoutWheel.withContents(of: mirror.wheel)
            allowed.menuBarActions = mirror.panel
        }
        return (allowed, false)
    }

    /// The write after `configuration.json` was saved. Everything is stored by
    /// then, so a failure needs no message: the next launch finishes the step.
    func finishSave() {
        guard canSave, settings.previousMirror != nil, saved == settings else { return }
        settings.finishSave()
        try? write()
    }

    /// Compares the file on disk also when this session changed nothing: a
    /// second copy of the app may have chosen another preset. A file that was
    /// deleted is written again, because this session still knows all of it.
    private func write() throws {
        guard settings != saved || isMissing else { return try requireBaseline() }
        let bytes = try settings.encoded()
        guard bytes.count <= Self.maximumBytes else {
            throw SavedLayoutFileError(message: Self.tooManyPresets)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordinationError: NSError?, operationError: (any Error)?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { destination in
            do {
                try requireBaseline()
                try bytes.write(to: destination, options: [.atomic, .completeFileProtectionUnlessOpen])
            } catch { operationError = error }
        }
        if let operationError { throw operationError }
        if let coordinationError { throw coordinationError }
        (baseline, saved) = (bytes, settings)
    }

    private var isMissing: Bool {
        do { return try read() == nil } catch { return false }
    }

    private func requireBaseline() throws {
        if isMissing { return }
        // A file that became unreadable changed too, also without a baseline.
        let isSame = (try? read() == baseline) ?? false
        guard isSame else {
            throw SavedLayoutFileError(message: "\(url.lastPathComponent) changed outside BetterTile. Quit and reopen BetterTile.")
        }
    }

    private func read() throws -> Data? {
        var source = url; source.removeAllCachedResourceValues()
        guard FileManager.default.fileExists(atPath: source.path)
            || (try? source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true else { return nil }
        let info = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= Self.maximumBytes else {
            throw CommandSettings.FileError.invalid
        }
        let handle = try FileHandle(forReadingFrom: source); defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maximumBytes + 1) ?? Data()
        guard data.count <= Self.maximumBytes else { throw CommandSettings.FileError.invalid }
        return data
    }
}
