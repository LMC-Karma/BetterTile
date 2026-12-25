// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import Foundation

/// The contents of `Command Settings.json`: everything about commands that
/// 0.7.4 and earlier cannot read. Those builds rewrite `configuration.json`
/// and drop what they do not know, so this file keeps the full values and a
/// record of what `configuration.json` got. See `merge(_:)`.
public struct CommandSettings: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let maximumPresets = 64

    /// What an older build reads from `configuration.json`.
    public struct Mirror: Codable, Equatable, Sendable {
        public var wheel: LayoutWheelConfiguration
        public var panel: [WindowAction]

        /// The values as they come back from the file.
        public init(_ configuration: BetterTileConfiguration) {
            let wheel = configuration.layoutWheel.normalized()
            let stored = (try? JSONEncoder().encode(wheel)).flatMap {
                try? JSONDecoder().decode(LayoutWheelConfiguration.self, from: $0)
            }
            self.wheel = (stored ?? wheel).normalized()
            panel = BetterTileConfiguration.normalizedMenuBarActions(configuration.menuBarActions)
        }
    }

    public private(set) var version = Self.currentVersion
    public private(set) var presets: [LayoutWheelPreset]
    public private(set) var activePreset: UUID
    /// By command ID. An ID from a newer version is kept.
    public var shortcuts: [String: KeyboardShortcut]
    /// The panel's items in order. Its window actions are also `menuBarActions`.
    public private(set) var panelItems: [AppCommand]
    public private(set) var mirror: Mirror
    /// Set from the first write of a save until its last one. It is what
    /// `configuration.json` holds when the second write did not happen.
    public private(set) var previousMirror: Mirror?

    /// First launch: the user's wheel becomes the first preset, unchanged.
    public init(_ configuration: BetterTileConfiguration) {
        let preset = LayoutWheelPreset(name: "My Wheel", icon: "circle.grid.3x3", contents: configuration.layoutWheel.normalized())
        presets = [preset]
        activePreset = preset.id
        shortcuts = [:]
        panelItems = configuration.menuBarActions.map(AppCommand.window)
        mirror = Mirror(configuration)
    }

    public var active: LayoutWheelPreset {
        presets.first { $0.id == activePreset } ?? presets[0]
    }

    // MARK: Changes in this session

    /// Takes the wheel and the panel's window actions that the app now uses.
    /// The mirror stays as it is until `beginSave(_:)`.
    public mutating func adopt(_ configuration: BetterTileConfiguration) {
        if let index = presets.firstIndex(where: { $0.id == activePreset }) {
            presets[index].contents = configuration.layoutWheel.normalized()
        }
        setPanelWindowActions(configuration.menuBarActions)
    }

    /// Returns the wheel to use, with the shared settings of `current`.
    public mutating func activate(_ id: UUID, current: LayoutWheelConfiguration) -> LayoutWheelConfiguration? {
        guard let preset = presets.first(where: { $0.id == id }) else { return nil }
        activePreset = id
        return current.withContents(of: preset.contents)
    }

    /// Refuses a list that leaves the active preset or two presets with one ID.
    public mutating func setPresets(_ next: [LayoutWheelPreset]) -> Bool {
        guard Self.valid(next, active: activePreset) else { return false }
        presets = next
        return true
    }

    /// The caller also writes the window actions to `menuBarActions`.
    public mutating func setPanelItems(_ items: [AppCommand]) {
        var seen = Set<AppCommand>()
        panelItems = items.filter { seen.insert($0).inserted }
    }

    public var panelWindowActions: [WindowAction] {
        panelItems.compactMap { if case let .window(action) = $0 { action } else { nil } }
    }

    private mutating func setPanelWindowActions(_ actions: [WindowAction]) {
        guard panelWindowActions != actions else { return }
        panelItems = actions.map(AppCommand.window) + panelItems.filter {
            if case .window = $0 { false } else { true }
        }
    }

    // MARK: Save

    /// The first write. `configuration.json` still holds the old mirror.
    public mutating func beginSave(_ configuration: BetterTileConfiguration) {
        adopt(configuration)
        let next = Mirror(configuration)
        guard next != mirror else { return }
        previousMirror = previousMirror ?? mirror
        mirror = next
    }

    /// The last write, after `configuration.json` holds the mirror.
    public mutating func finishSave() { previousMirror = nil }

    // MARK: Launch

    /// Compares `configuration.json` with the mirror, takes in what an older
    /// build edited, and gives the app the full values. Returns true when the
    /// files need a save.
    public mutating func merge(_ configuration: inout BetterTileConfiguration) -> Bool {
        let stored = Mirror(configuration)
        var needsSave = previousMirror != nil
        if stored.wheel == mirror.wheel {
            configuration.layoutWheel = stored.wheel.withContents(of: active.contents)
        } else if stored.wheel == previousMirror?.wheel {
            configuration.layoutWheel = active.contents
        } else if let running = presetOfOlderCopy(stored.wheel) {
            activePreset = running.id
            configuration.layoutWheel = stored.wheel.withContents(of: running.contents)
            needsSave = true
        } else {
            // After an interrupted save, the older build started from either mirror.
            let base = [mirror.wheel, previousMirror?.wheel].compactMap { $0 }
                .min { $0.differences(from: stored.wheel) < $1.differences(from: stored.wheel) } ?? mirror.wheel
            configuration.layoutWheel = stored.wheel.withContents(of: active.contents.merging(stored.wheel, since: base))
            needsSave = true
        }
        if stored.panel == mirror.panel || stored.panel == previousMirror?.panel {
            configuration.menuBarActions = panelWindowActions
        } else {
            needsSave = true
        }
        adopt(configuration)
        // The save that follows must start from what the file really holds.
        if needsSave { (previousMirror, mirror) = (nil, stored) }
        return needsSave
    }

    /// An older build that ran during a preset change still held the wheel of
    /// the preset before it, and then saved another setting. That is a choice
    /// of preset, not an edit of the active one.
    private func presetOfOlderCopy(_ stored: LayoutWheelConfiguration) -> LayoutWheelPreset? {
        guard ![mirror.wheel, previousMirror?.wheel].contains(where: { $0?.differences(from: stored) == 0 }) else { return nil }
        return presets.first { preset in
            var older = BetterTileConfiguration()
            older.layoutWheel = stored.withContents(of: preset.contents)
            return preset.id != activePreset && Mirror(older).wheel == stored
        }
    }

    /// `configuration.json` is missing: give the app the wheel and panel back.
    public mutating func restore(_ configuration: inout BetterTileConfiguration) {
        configuration.layoutWheel = active.contents
        configuration.menuBarActions = panelWindowActions
    }

    // MARK: File

    public enum FileError: Error, Equatable { case newer, invalid }

    public static func decode(_ data: Data) throws -> CommandSettings {
        struct Header: Decodable { let version: Int }
        let decoder = JSONDecoder()
        guard let version = try? decoder.decode(Header.self, from: data).version else { throw FileError.invalid }
        guard version <= currentVersion else { throw FileError.newer }
        guard version == currentVersion, var value = try? decoder.decode(Self.self, from: data),
              valid(value.presets, active: value.activePreset),
              value.shortcuts.count <= 1024, value.shortcuts.values.allSatisfy(\.isUsable) else { throw FileError.invalid }
        for index in value.presets.indices { value.presets[index].contents = value.presets[index].contents.normalized() }
        return value
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.userInfo[.keepsAppCommands] = true
        return try encoder.encode(self)
    }

    private static func valid(_ presets: [LayoutWheelPreset], active: UUID) -> Bool {
        !presets.isEmpty && presets.count <= maximumPresets && Set(presets.map(\.id)).count == presets.count
            && presets.contains { $0.id == active } && presets.allSatisfy { !$0.name.isEmpty && $0.name.utf8.count <= 256 }
    }
}

public extension KeyboardShortcut {
    /// A key that Carbon can register, with at least one ordinary modifier.
    var isUsable: Bool {
        keyCode <= 127 && !modifiers.isEmpty && modifiers.subtracting([.control, .option, .shift, .command]).isEmpty
            && !keyLabel.isEmpty && keyLabel.utf8.count <= 32
    }
}

extension LayoutWheelConfiguration {
    /// The preset part of `other`: slots, groups, layout and levels. Triggers,
    /// size and style stay.
    public func withContents(of other: Self) -> Self {
        var result = self
        result.style = other.style
        result.levelCount = other.levelCount
        result.innerSlots = other.innerSlots
        result.outerSlots = other.outerSlots
        result.groupedInnerSlots = other.groupedInnerSlots
        result.groupOverrides = other.groupOverrides
        return result
    }

    func differences(from other: Self) -> Int {
        let slots = [\Self.innerSlots, \.outerSlots, \.groupedInnerSlots].map { path in
            zip(self[keyPath: path], other[keyPath: path]).count { $0 != $1 }
        }
        return slots.reduce(0, +) + (style == other.style ? 0 : 1) + (levelCount == other.levelCount ? 0 : 1)
            + LayoutWheelSector.allCases.count { groupOverrides[$0.rawValue] != other.groupOverrides[$0.rawValue] }
    }

    /// Puts only what differs between `base` and `edited` into this wheel. A
    /// slot that an older build left alone keeps its newer command, although
    /// that build saw it as Empty.
    func merging(_ edited: Self, since base: Self) -> Self {
        var result = self
        if edited.style != base.style { result.style = edited.style }
        if edited.levelCount != base.levelCount { result.levelCount = edited.levelCount }
        for path in [\Self.innerSlots, \.outerSlots, \.groupedInnerSlots] {
            for index in base[keyPath: path].indices where edited[keyPath: path][index] != base[keyPath: path][index] {
                result[keyPath: path][index] = edited[keyPath: path][index]
            }
        }
        for sector in LayoutWheelSector.allCases where edited.groupOverrides[sector.rawValue] != base.groupOverrides[sector.rawValue] {
            guard let group = edited.groupOverrides[sector.rawValue] else {
                result.groupOverrides[sector.rawValue] = nil
                continue
            }
            let old = base.groupOverrides[sector.rawValue] ?? .defaults(at: sector)
            var mine = groupOverrides[sector.rawValue] ?? .defaults(at: sector)
            if group.quickAction != old.quickAction { mine.quickAction = group.quickAction }
            // Children can be removed and moved, so follow the edits, not the positions.
            mine.options = (mine.options.count == old.options.count
                ? mine.options.applying(group.options.difference(from: old.options)) : nil) ?? group.options
            result.groupOverrides[sector.rawValue] = mine
        }
        return result
    }
}
