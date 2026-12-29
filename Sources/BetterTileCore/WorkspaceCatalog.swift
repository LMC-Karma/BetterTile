// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Foundation

/// Local identity survives renames, layout changes and replacement of a native Space.
public struct WorkspaceID: Hashable, Sendable {
    public let rawValue: UUID

    public init(rawValue: UUID = UUID()) { self.rawValue = rawValue }
}

/// Workspace files use the names in Settings. Older internal mode names
/// and retired modes are not valid choices for a new workspace.
public enum WorkspaceDefaultMode: String, CaseIterable, Codable, Sendable {
    case manual, adaptive, tabbed

    public var mode: LayoutMode {
        switch self {
        case .manual: .manual
        case .adaptive: .bento
        case .tabbed: .tabbed
        }
    }
}

public struct WorkspaceCatalog: Sendable {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: WorkspaceID
        public var name: String
        /// A generated storage name must never override the live number
        /// when a desktop is rearranged or appears on a different display.
        public internal(set) var usesDesktopNumber = false
        public var customName: String? { usesDesktopNumber ? nil : name }
        public func hasName(_ other: String) -> Bool {
            name.compare(other, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        public var remindAtSignIn: Bool
        /// A new session inherits the app default when no override is saved.
        public var defaultMode: WorkspaceDefaultMode?
        public private(set) var defaultLayoutFile: String?

        public init(id: WorkspaceID = WorkspaceID(), name: String, remindAtSignIn: Bool = false,
                    defaultMode: WorkspaceDefaultMode? = nil, usesDesktopNumber: Bool = false) {
            self.id = id
            self.name = name
            self.usesDesktopNumber = usesDesktopNumber && name.hasPrefix("Desktop ")
            self.remindAtSignIn = remindAtSignIn
            self.defaultMode = defaultMode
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
