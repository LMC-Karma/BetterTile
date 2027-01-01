// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Darwin
import Foundation

/// The caller owns opt-in. Creating the store and loading a missing file write nothing.
@MainActor final class WorkspaceStore {
    struct Record: Codable, Equatable {
        var id: UUID
        var name: String {
            didSet { if name != oldValue { usesDesktopNumber = nil } }
        }
        var defaultLayoutFile: String?
        var remindAtSignIn: Bool
        var checkpoint: SavedLayoutDocument?
        var reservation: WorkspaceReservation? = nil
        var followsChanges: Bool? = nil
        var defaultMode: WorkspaceDefaultMode? = nil
        /// Present even for empty desktops. It is the saved mode, which
        /// can differ from a later change to the desktop's default.
        var setupMode: WorkspaceDefaultMode? = nil
        var usesDesktopNumber: Bool? = nil
        /// The slots of `checkpoint.floats` that had no room in a pane. The user floated the others.
        var automaticFloats: [String]? = nil

        // Old records omit defaultMode. A mode never authorizes linking a
        // desktop, opening apps or applying an arrangement.
        enum CodingKeys: String, CodingKey, CaseIterable {
            case id, name, defaultLayoutFile, checkpoint, reservation, followsChanges, defaultMode, setupMode, usesDesktopNumber, automaticFloats
            case remindAtSignIn = "prepareAtLogin"
        }
    }

    private struct Document: Encodable {
        let version = 1
        let records: [Record]
    }

    static let maximumBytes = 256 * 1024
    private static let maximumRecords = 128
    let url: URL
    private(set) var problem: String?
    private var baseline: Data?
    private var loadFailed = false

    init(url: URL) {
        self.url = url
    }

    func load() -> [Record] {
        do {
            let data = try read()
            let records = try data.map(Self.decode) ?? []
            baseline = data
            loadFailed = false
            problem = nil
            return records
        } catch {
            baseline = nil
            loadFailed = true
            problem = "BetterTile couldn’t read the workspaces file, so it left the file unchanged. Fix or move the file, then reload."
            return []
        }
    }

    /// Forget Setup leaves a validated, empty versioned document. An initial
    /// save can replace that document, never an unseen set of workspaces.
    func recognizeEmptyStore() {
        guard !loadFailed, baseline == nil, let data = try? read(),
              (try? Self.decode(data).isEmpty) == true else { return }
        baseline = data
    }

    /// Do not authorize a restore from a file that changed since display.
    func isCurrent() -> Bool {
        guard !loadFailed else { return false }
        do { return try read() == baseline } catch { return false }
    }

    @discardableResult func save(_ records: [Record]) -> Bool {
        guard !loadFailed else { return false }
        do {
            try Self.validateWorkspaceFields(records)
            for record in records {
                if let capture = record.checkpoint { try SavedLayoutValidator.requireValid(capture) }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(Document(records: records))
            guard data.count <= Self.maximumBytes else {
                problem = "Workspaces exceed the 256 KiB limit."
                return false
            }
            try write(data)
            baseline = data
            problem = nil
            return true
        } catch {
            problem = (error as? SavedLayoutFileError)?.message ?? "BetterTile couldn’t save the workspaces file."
            return false
        }
    }

    /// Pass the checkpoint through Core's strict field and tree checks before recursive decoding.
    private static func decode(_ data: Data) throws -> [Record] {
        struct Header: Decodable { let version: Int }
        let decoder = JSONDecoder()
        guard try decoder.decode(Header.self, from: data).version == 1,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(root.keys) == ["version", "records"],
              let entries = root["records"] as? [[String: Any]], entries.count <= maximumRecords else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let fields = Set(Record.CodingKeys.allCases.map(\.rawValue))
        let records = try entries.map { entry in
            guard fields.isSuperset(of: entry.keys) else { throw CocoaError(.fileReadCorruptFile) }
            if let value = entry["reservation"] {
                guard let fields = value as? [String: Any], Set(fields.keys) == ["display", "position"] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
            var metadata = entry
            let checkpoint = metadata.removeValue(forKey: "checkpoint")
            var record = try decoder.decode(Record.self, from: JSONSerialization.data(withJSONObject: metadata))
            if let checkpoint, !(checkpoint is NSNull) {
                guard let object = checkpoint as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
                record.checkpoint = try SavedLayoutValidator.decode(JSONSerialization.data(withJSONObject: object))
            }
            return record
        }
        try validateWorkspaceFields(records)
        return records
    }

    private static func validateWorkspaceFields(_ records: [Record]) throws {
        let invalid = SavedLayoutFileError(message: "The workspace names, IDs, layout files or checkpoints are invalid.")
        guard records.count <= maximumRecords, Set(records.map(\.id)).count == records.count else { throw invalid }
        var reserved = Set<WorkspaceReservation>()
        for record in records {
            if let slot = record.reservation {
                guard !record.remindAtSignIn, (1...16).contains(slot.position),
                      reserved.insert(slot).inserted else { throw invalid }
            }
            guard record.name.utf8.count <= 256,
                  !record.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  record.name.rangeOfCharacter(from: .controlCharacters) == nil,
                  record.defaultLayoutFile.map(DisplayTriggerDocument.isValidLayoutFile) ?? true else { throw invalid }

            if let mode = record.setupMode {
                guard record.reservation != nil, record.followsChanges != true, !record.remindAtSignIn,
                      record.checkpoint.map({ $0.mode == mode.mode }) ?? true else { throw invalid }
            }
            if let floats = record.automaticFloats {
                guard Set(floats).count == floats.count,
                      Set(floats).isSubset(of: record.checkpoint?.floats.map(\.slot) ?? []) else { throw invalid }
            }
            guard let capture = record.checkpoint else { continue }
            // A capture has generated role IDs and one app per role. Edited layouts
            // can also carry free-form IDs, names and App Group references.
            guard capture.name == "Workspace", !capture.keepForNewWindows, capture.extraWindows == .float,
                  capture.mode != .manual || capture.paneGap == 0 else { throw invalid }
            for (index, slot) in capture.slots.enumerated() {
                guard slot.id == "slot-\(index + 1)", slot.prefer.count == 1,
                      case .app = slot.prefer[0] else { throw invalid }
            }
            for (index, group) in capture.groups.enumerated() {
                guard group.id == "group-\(index + 1)" else { throw invalid }
            }
        }
    }

    private func write(_ data: Data) throws {
        let changed = SavedLayoutFileError(message: "Workspaces changed outside BetterTile. Reload before saving.")
        if baseline == nil {
            // Check the path before creating directories, even on a first save without a load.
            guard try read() == nil else { throw changed }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        var coordinationError: NSError?
        var operationError: (any Error)?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { destination in
            do {
                guard destination.standardizedFileURL == url.standardizedFileURL,
                      try read() == baseline else { throw changed }
                try replacePrivately(data, at: destination)
            } catch { operationError = error }
        }
        if let operationError { throw operationError }
        if let coordinationError { throw coordinationError }
    }

    // Foundation's atomic write inherits the process umask (typically 0644).
    // Create the replacement owner-only before writing a single byte.
    private func replacePrivately(_ data: Data, at destination: URL) throws {
        let path = destination.deletingLastPathComponent().path
        let parent = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
        let directory = open(parent, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard directory >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(directory) }
        let temporary = ".workspaces-\(UUID().uuidString)"
        let descriptor = openat(directory, temporary, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { unlinkat(directory, temporary, 0) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        guard try read() == baseline,
              renameatx_np(directory, temporary, directory, destination.lastPathComponent,
                           baseline == nil ? UInt32(RENAME_EXCL) : 0) == 0 else {
            throw SavedLayoutFileError(message: "Workspaces changed outside BetterTile. Reload before saving.")
        }
    }

    /// Open without following links and check the same descriptor we read, including after a replacement.
    private func read() throws -> Data? {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        // macOS exposes temporary directories through these two system links.
        let path = url.path
        let source = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
        let descriptor = open(source, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw CocoaError(.fileReadUnknown)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= Self.maximumBytes else { throw CocoaError(.fileReadCorruptFile) }
        let data = try handle.read(upToCount: Self.maximumBytes + 1) ?? Data()
        guard data.count == info.st_size else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }
}
