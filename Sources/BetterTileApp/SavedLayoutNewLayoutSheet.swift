// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileMacOS
import Observation
import SwiftUI

struct SavedLayoutNewSetup {
    var name = "Untitled Layout"
    var mode: LayoutMode = .bento
    var preset: TabbedPreset = .columns

    var showsPresets: Bool { mode != .manual }
    var nameIssue: String? {
        SavedLayoutValidator.validate(SavedLayoutDocument(name: name, mode: .manual))
            .first(where: { $0.path == "$.name" })?.message
    }
}

enum SavedLayoutEditorAction {
    case new(SavedLayoutNewSetup), open(URL, applying: Bool = false), importFile(URL), reload(URL)
    case mode(LayoutMode), preset(TabbedPreset), capture, updateFromDesktop, updateFromFile(URL), cancelDraft

    var allowedDuringApply: Bool {
        if case .open = self { return true }
        return false
    }

    var changesGeometry: Bool {
        switch self { case .mode, .preset: true; default: false }
    }
}

/// Creation changes only the local editor. The page owns Apply separately.
@MainActor @Observable final class SavedLayoutCreation {
    var showingSetup = false
    var setupToContinue: SavedLayoutNewSetup?
    var pending: SavedLayoutEditorAction?
    var updateToConfirm: SavedLayoutEditorAction?
    private(set) var isDraft = false
    private var returnURL: URL?

    func openSetup() { setupToContinue = nil; showingSetup = true }
    func cancelSetup() { setupToContinue = nil; showingSetup = false }
    func continueSetup(_ setup: SavedLayoutNewSetup) { setupToContinue = setup; showingSetup = false }

    /// Sheet dismissal precedes any replacement alert. Cancel has no editor or Apply effects.
    func setupDismissed(editor: SavedLayoutEditor, isApplying: Bool) -> SavedLayoutEditorAction? {
        guard let setup = setupToContinue else { return nil }
        setupToContinue = nil
        return request(.new(setup), editor: editor, isApplying: isApplying)
    }

    func confirmationTitle(editor: SavedLayoutEditor) -> String {
        switch pending {
        case .cancelDraft?: "Discard this draft?"
        case .mode?, .preset?: "Continue with this change?"
        default: editor.url != nil && editor.isDirty ? "Discard unsaved changes?" : "Replace this draft?"
        }
    }

    func request(_ action: SavedLayoutEditorAction, editor: SavedLayoutEditor, isApplying: Bool) -> SavedLayoutEditorAction? {
        guard !isApplying || action.allowedDuringApply else { return nil }
        if action.changesGeometry || editor.hasInvalidSource || editor.isDirty || (editor.document != nil && editor.url == nil) {
            pending = action
            return nil
        }
        return action
    }

    func keepEditing() { pending = nil }
    func discardDraft() -> SavedLayoutEditorAction? {
        defer { pending = nil }
        return pending
    }

    /// A refused new layout keeps the current draft and draft state.
    @discardableResult func begin(_ setup: SavedLayoutNewSetup, editor: SavedLayoutEditor) -> Bool {
        let previousURL = editor.url
        guard editor.newLayout(mode: setup.mode) else { return false }
        if !isDraft { returnURL = previousURL }
        if setup.showsPresets { editor.setPreset(setup.preset) }
        editor.edit { $0.name = setup.name }
        editor.resetHistory()
        isDraft = true
        return true
    }

    @discardableResult func save(editor: SavedLayoutEditor) -> Bool {
        guard editor.save(as: editor.document?.name) else { return false }
        isDraft = false
        returnURL = nil
        return true
    }

    @discardableResult func cancel(editor: SavedLayoutEditor) -> Bool {
        // A failed reload must keep the draft, just like any other editor load.
        if let returnURL {
            guard editor.load(returnURL) else { return false }
        } else { editor.clearDraft() }
        finish()
        return true
    }

    func finish() { isDraft = false; returnURL = nil }
}

struct SavedLayoutNewLayoutSheet: View {
    @State var setup = SavedLayoutNewSetup()
    let onCancel: () -> Void
    let onContinue: (SavedLayoutNewSetup) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s4) {
            VStack(alignment: .leading, spacing: 2) {
                Text("New Layout").font(SettingsFont.sheetTitle).foregroundStyle(SettingsColor.text1)
                Text("Start from an empty arrangement and choose the apps.")
                    .font(SettingsFont.control).foregroundStyle(SettingsColor.text2)
            }
            SettingsGroup {
                SettingsRow("Layout name") {
                    TextField("Layout name", text: $setup.name).savedLayoutWell().frame(width: 250)
                }
                SettingsRow("Mode") { LayoutModePicker("Mode", selection: $setup.mode).fixedSize() }
            }
            if setup.showsPresets {
                // Picture tiles, as today's starting arrangements, in the shared choice style.
                SettingsGroup("Starting arrangement") {
                    HStack(alignment: .top, spacing: SettingsSpacing.s2) {
                        ForEach(TabbedPreset.allCases, id: \.self) { preset in
                            PictureChoice(SavedLayoutCanvas.shape(SavedLayoutCanvas.presetLayout(preset, panes: [])).name,
                                          isSelected: setup.preset == preset, action: { setup.preset = preset }) {
                                LayoutGlyphView(.layout(preset), size: 36)
                            }
                        }
                    }
                    .padding(SettingsSpacing.s3)
                }
            } else {
                Text("Add apps on the canvas, then set each window’s position and size.")
                    .font(SettingsFont.body).foregroundStyle(SettingsColor.text2)
                    .padding(.horizontal, SettingsMetrics.groupEdgeInset)
            }
            HStack(alignment: .center, spacing: SettingsSpacing.s2) {
                Text(setup.nameIssue ?? "Next: add apps on the canvas. This creates a draft. It does not save or apply a layout.")
                    .font(SettingsFont.caption).foregroundStyle(setup.nameIssue == nil ? SettingsColor.text2 : SettingsColor.problem)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Continue to Apps") { onContinue(setup) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(setup.nameIssue != nil)
            }
            .buttonBorderShape(.capsule)
        }.font(SettingsFont.body).padding(20).frame(width: 560).interactiveDismissDisabled()
    }
}
