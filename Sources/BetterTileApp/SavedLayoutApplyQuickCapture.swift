// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation

enum SavedLayoutQuickCapture {
    /// There is nothing to save yet. This is not a failure.
    struct NothingToSave: LocalizedError {
        let errorDescription: String?
        static let noWindows = NothingToSave(errorDescription: "There are no windows to save on this desktop.")
        static let noWindowsForUpdate = NothingToSave(errorDescription: "There are no windows on this desktop.")
        static let noPanesForUpdate = NothingToSave(errorDescription: "The windows on this desktop are not in panes yet.")
    }

    /// A captured layout has no file yet, so a path inside one helps nobody.
    static func reason(_ error: any Error) -> String {
        (error as? SavedLayoutValidationError)?.issues.map(\.message).joined(separator: " ") ?? error.localizedDescription
    }

    static func subtitle(for document: SavedLayoutDocument, appNames: [String: String] = [:]) -> String {
        var seen = Set<String>()
        var names = document.slots.map { slot -> String in
            switch slot.prefer.first {
            case let .group(name): return name
            case let .app(id):
                let name = appNames[id]?.trimmingCharacters(in: .whitespacesAndNewlines)
                return name.flatMap { !$0.isEmpty && $0 != id ? $0 : nil } ?? "an app that is not installed"
            case nil: return "Any window"
            }
        }.filter { seen.insert($0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)).inserted }
            .map { $0.count > 48 ? String($0.prefix(47)) + "…" : $0 }
        if names.first == "an app that is not installed" { names[0] = "An app that is not installed" }
        return names.prefix(2).joined(separator: " + ") + (names.count > 2 ? " + \(names.count - 2) more" : "")
    }
    static func name(for document: SavedLayoutDocument, existingNames: [String], appNames: [String: String] = [:]) -> String {
        var seen = Set<String>(), apps: [String] = []
        // Capture slot order is stable; repeated app names appear only once. Display names
        // come from the application catalog, never from a bundle-ID fallback.
        for slot in document.slots {
            let bundle = slot.prefer.compactMap { if case let .app(id) = $0 { id } else { nil } }.first
            let resolved = bundle.flatMap { appNames[$0] }?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = resolved.flatMap { !$0.isEmpty && $0 != bundle ? $0 : nil } ?? "This app"
            let key = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            if seen.insert(key).inserted { apps.append(name.count > 48 ? String(name.prefix(47)) + "…" : name) }
        }
        let approved = ["Single Pane", "2 Columns", "2 Rows", "Main + 2", "2×2 Grid"]
        let shape = document.layout.map { SavedLayoutCanvas.shape($0).name }
        let fallback = shape.flatMap { approved.contains($0) ? $0 : nil } ?? document.mode.title
        let joined = apps.prefix(2).joined(separator: " + ") + (apps.count > 2 ? " + \(apps.count - 2) more" : "")
        let base = String((apps.isEmpty ? fallback : joined).prefix(120))
        let names = Set(existingNames.map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) })
        func exists(_ value: String) -> Bool { names.contains(value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)) }
        var value = base
        var suffix = 2
        while exists(value) { value = "\(base) \(suffix)"; suffix += 1 }
        return value
    }

    /// - Parameter updating: The document replaces the shape of a layout, so it
    ///   must not fall back to Manual.
    static func document(from setup: SavedLayoutCaptureSetup, existingNames: [String], appNames: [String: String] = [:],
                         updating: Bool = false) throws -> SavedLayoutDocument {
        var setup = setup
        let outside = windowsOutside(setup)
        setup.windows.removeAll { window in outside.contains { $0.id == window.id } }
        if setup.windows.isEmpty, !outside.isEmpty {
            throw NothingToSave(errorDescription: "Every window of this desktop is outside this display, so there is nothing to save.")
        }
        if setup.windows.isEmpty, !setup.unnamed.isEmpty {
            throw NothingToSave(errorDescription: "BetterTile couldn’t identify \(ListFormatter.localizedString(byJoining: Array(Set(setup.unnamed)).sorted())), so there is nothing to save.")
        }
        let checked = Set(setup.windows.map(\.id))
        var input = try SavedLayoutCaptureSelection.input(session: setup.session, windows: setup.windows,
                                                          checked: checked, workArea: setup.workArea)
        if !input.session.hasPanes {
            guard !setup.windows.isEmpty else { throw updating ? NothingToSave.noWindowsForUpdate : .noWindows }
            let lone = singlePane(in: setup)
            guard !updating || lone != nil || input.session.mode == .manual else { throw NothingToSave.noPanesForUpdate }
            // Without a pane, save the windows where they are.
            input = try SavedLayoutCaptureSelection.input(session: lone ?? .manual, windows: setup.windows,
                                                          checked: checked, workArea: setup.workArea)
        }
        var document = try SavedLayoutCapture.capture(name: input.session.mode.title, input: input)
        document.name = name(for: document, existingNames: existingNames, appNames: appNames)
        return document
    }

    private static func windowsOutside(_ setup: SavedLayoutCaptureSetup) -> [SavedLayoutEligibleWindow] {
        setup.windows.filter { $0.frame.intersection(setup.workArea) == nil }
    }

    /// Names the windows that the saved layout does not have, or nil.
    static func leftOut(of setup: SavedLayoutCaptureSetup, appNames: [String: String]) -> String? {
        func sentence(_ names: [String], _ one: String, _ several: String) -> String? {
            var seen = Set<String>()
            let names = names.filter { seen.insert($0).inserted }
            return names.isEmpty ? nil : ListFormatter.localizedString(byJoining: names) + (names.count == 1 ? one : several)
        }
        let notes = [
            sentence(windowsOutside(setup).map { appNames[$0.bundleID] ?? "A window" },
                     " is outside this display, so it was left out.", " are outside this display, so they were left out."),
            sentence(setup.skipped.filter { !setup.inDock.contains($0) }, " was not ready, so it was left out.", " were not ready, so they were left out."),
            sentence(setup.unnamed, " couldn’t be identified, so it was left out.", " couldn’t be identified, so they were left out."),
            sentence(setup.inDock, " stayed minimized, so it was left out.", " stayed minimized, so they were left out."),
        ].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    /// Adaptive fills the display with a window that is alone, without a pane for it.
    /// The user sees one pane, so save one.
    private static func singlePane(in setup: SavedLayoutCaptureSetup) -> SavedLayoutSession? {
        let tiled = setup.windows.filter { $0.constraints.isResizable && $0.constraints.isMovable }
        guard case var .bento(state) = setup.session, tiled.count == 1, let lone = tiled.first else { return nil }
        state.root = .leaf(lone.id)
        state.floatingWindowIDs.remove(lone.id)
        // Terminal takes whole rows and still fills the only pane. A window that
        // the user made smaller does not. That one is saved where it is.
        guard let pane = state.placements(in: setup.workArea, constraints: [lone.id: lone.constraints]).first?.frame,
              SteppedSizeAcceptance.evaluate(requested: pane, actual: lone.frame) != .rejected else { return nil }
        return .bento(state)
    }

    @MainActor @discardableResult static func save(model: BetterTileModel, editor: SavedLayoutEditor, displayID: DisplayID, replacingDraft: Bool = false,
                                                       didLeaveOut: (String) -> Void = { _ in }) -> String {
        guard let applier = model.savedLayoutApplier else { return "Couldn’t save: Saved Layouts are unavailable. Nothing was saved." }
        return save(applier: applier, editor: editor, displayID: displayID, replacingDraft: replacingDraft, didLeaveOut: didLeaveOut)
    }

    @MainActor @discardableResult static func save(applier: SavedLayoutApplier, editor: SavedLayoutEditor, displayID: DisplayID, replacingDraft: Bool = false,
                                                       didLeaveOut: (String) -> Void = { _ in }) -> String {
        do {
            let setup = try applier.captureSetup(displayID: displayID)
            // Read names from disk so a library refresh failure cannot create a duplicate name.
            let names = try editor.files.entries().compactMap { try? SavedLayoutValidator.decode(editor.files.read($0)).name }
            let appNames = Dictionary(uniqueKeysWithValues: Set(setup.windows.map(\.bundleID)).compactMap { id in
                applier.application(id).map { (id, $0.name) }
            })
            let document = try document(from: setup, existingNames: names, appNames: appNames)
            let url = try editor.files.create(SavedLayoutValidator.encode(document))
            editor.refreshLibrary()
            let leftOut = leftOut(of: setup, appNames: appNames)
            leftOut.map(didLeaveOut)
            let note = leftOut.map { " " + $0 } ?? ""
            let message: String
            if editor.isDirty && !replacingDraft {
                message = "Saved “\(document.name)” to the library.\(note) Your open draft was kept. Choose the new layout from the library to edit it."
            } else {
                editor.load(url)
                // A layout without a pane tree is Manual. Say so when the desktop has another mode.
                let mode = setup.session.mode == document.mode ? "" : " as a Manual layout, because \(setup.session.mode.title) has no pane for "
                    + (document.slots.count == 1 ? "this window" : "these windows")
                message = "Saved “\(document.name)”\(mode).\(note) Choose Apply to bring these windows back."
            }
            editor.message = message
            return message
        } catch {
            if error is NothingToSave {
                editor.message = reason(error)
                return reason(error)
            }
            let message = "Couldn’t save: \(reason(error)) Nothing was saved."
            editor.reportFailure(message)
            return message
        }
    }
}
