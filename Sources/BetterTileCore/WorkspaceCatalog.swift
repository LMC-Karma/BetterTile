// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Foundation

/// Local identity survives renames, layout changes and replacement of a native Space.
public struct WorkspaceID: Hashable, Sendable {
    public let rawValue: UUID

    public init(rawValue: UUID = UUID()) { self.rawValue = rawValue }
}

public struct WorkspaceCatalog: Sendable {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: WorkspaceID
        public var name: String
        public var remindAtSignIn: Bool
        public private(set) var defaultLayoutFile: String?

        public init(id: WorkspaceID = WorkspaceID(), name: String, remindAtSignIn: Bool = false) {
            self.id = id
            self.name = name
            self.remindAtSignIn = remindAtSignIn
        }

        /// The app supplies current Saved Layout library filenames. A failed edit keeps the old choice.
        @discardableResult
        public mutating func setDefaultLayoutFile(_ file: String?, in library: Set<String>) -> Bool {
            if let file, !DisplayTriggerDocument.isValidLayoutFile(file) || !library.contains(file) {
                return false
            }
            defaultLayoutFile = file
            return true
        }
    }

    public private(set) var entries: [Entry] = []

    public init(entries: [Entry] = []) {
        for entry in entries { set(entry) }
    }

    public mutating func set(_ entry: Entry) {
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index] = entry
        } else {
            entries.append(entry)
        }
    }

    public mutating func remove(_ id: WorkspaceID) {
        entries.removeAll { $0.id == id }
    }
}
