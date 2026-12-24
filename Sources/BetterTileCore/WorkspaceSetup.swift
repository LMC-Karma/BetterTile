// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Foundation

/// A portable recipe has no authority to reserve a display, open an app,
/// change a permission, or provide a path. Preview and import use one value.
public struct WorkspaceSetup: Sendable {
    public struct Desktop: Sendable {
        public let name: String
        public let layout: String?
        public let defaultMode: WorkspaceDefaultMode?
        public let remindAtSignIn: Bool
    }

    public let layouts: [SavedLayoutDocument]
    public let desktops: [Desktop]

    private struct File: Decodable {
        struct Layout: Decodable {
            var columns: [String]?
            var tabs: [String]?
            var widths: [Int]?
            var follow: Bool?
        }
        struct Desktop: Decodable {
            var defaultLayout: String?
            var defaultMode: WorkspaceDefaultMode?
            var remindAtSignIn: Bool?
            var prepareAtLogin: Bool? // Version 1 spelling. This has always meant a reminder.
        }
        var version: Int
        var layouts: [String: Layout]
        var desktops: [String: Desktop]?
    }

    public init(data: Data) throws {
        let json = try SavedLayoutValidator.removingLineComments(data)
        guard let root = try JSONSerialization.jsonObject(with: json) as? [String: Any],
              Set(root.keys).isSubset(of: ["version", "layouts", "desktops"]),
              let file = try? JSONDecoder().decode(File.self, from: json), file.version == 1,
              !file.layouts.isEmpty else {
            throw savedLayoutError("$", "Use setup version 1 with layouts and optional desktops.")
        }
        func names(_ key: String, allowed: Set<String>) throws -> [String] {
            guard let raw = root[key] else { return [] }
            guard let items = raw as? [String: [String: Any]], items.count <= 100 else {
                throw savedLayoutError(key, "Use a named object with up to 100 entries.")
            }
            var seen = Set<String>()
            for (name, values) in items {
                guard !name.isEmpty, name.utf8.count <= 256, name.count <= 80,
                      name == name.trimmingCharacters(in: .whitespacesAndNewlines),
                      name.rangeOfCharacter(from: .controlCharacters) == nil,
                      seen.insert(name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)).inserted
                else { throw savedLayoutError(key, "Choose distinct names of 1 to 80 characters.") }
                guard Set(values.keys).isSubset(of: allowed), !values.values.contains(where: { $0 is NSNull })
                else { throw savedLayoutError(name, "Remove unknown or null fields.") }
            }
            return items.keys.sorted()
        }

        let layoutNames = try names("layouts", allowed: ["columns", "tabs", "widths", "follow"])
        layouts = try layoutNames.map { name in
            guard let spec = file.layouts[name], (spec.columns == nil) != (spec.tabs == nil),
                  let apps = spec.columns ?? spec.tabs,
                  (spec.columns == nil ? 1...12 : 2...6).contains(apps.count),
                  apps.allSatisfy({ $0.wholeMatch(of: /[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+/) != nil }) else {
                throw savedLayoutError(name, "Choose 2–6 columns or 1–12 tabs with application bundle identifiers.")
            }
            let slots = apps.enumerated().map { SavedLayoutSlot(id: "p\($0.offset + 1)", bundleID: $0.element) }
            let document: SavedLayoutDocument
            if spec.columns != nil {
                var ratios = Array(repeating: 1.0 / Double(slots.count), count: slots.count)
                if let widths = spec.widths {
                    guard widths.count == slots.count, widths.allSatisfy({ (1...100).contains($0) }),
                          widths.reduce(0, +) == 100 else {
                        throw savedLayoutError(name, "Column widths must be positive percentages totaling 100.")
                    }
                    ratios = widths.map { Double($0) / 100 }
                }
                document = .init(name: name, mode: .bento,
                    layout: .split(axis: .vertical, ratios: ratios, children: slots.map { .slot($0.id) }),
                    slots: slots, paneGap: 6, keepForNewWindows: spec.follow ?? false)
            } else {
                guard spec.widths == nil else { throw savedLayoutError(name, "Only columns take widths.") }
                document = .init(name: name, mode: .tabbed, layout: .group("main"), slots: slots,
                    groups: [.init(id: "main", slots: slots.map(\.id), selected: slots.first?.id)],
                    paneGap: 6, keepForNewWindows: spec.follow ?? false)
            }
            try SavedLayoutValidator.requireValid(document)
            return document
        }
        desktops = try names("desktops", allowed: ["defaultLayout", "defaultMode", "remindAtSignIn", "prepareAtLogin"]).map { name in
            let spec = file.desktops?[name]
            if let reference = spec?.defaultLayout, !layoutNames.contains(reference) {
                throw savedLayoutError(name, "Use a layout name from this setup.")
            }
            guard spec?.remindAtSignIn == nil || spec?.prepareAtLogin == nil else {
                throw savedLayoutError(name, "Use only remindAtSignIn. Remove the older prepareAtLogin key.")
            }
            return Desktop(name: name, layout: spec?.defaultLayout, defaultMode: spec?.defaultMode,
                           remindAtSignIn: spec?.remindAtSignIn ?? spec?.prepareAtLogin ?? false)
        }
    }
}
