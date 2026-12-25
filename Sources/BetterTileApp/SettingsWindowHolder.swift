// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS

/// Keeps the Settings window while it is open and for a minute after, so that it comes back at once.
/// Then its pages, pictures and lists go; only its place and unsaved drafts stay for the next opening.
@MainActor final class SettingsWindowHolder {
    /// The editors whose drafts the user has to save.
    @MainActor struct Drafts {
        var layout = SavedLayoutEditor()
        var workspace = WorkspaceSettingsEditor()

        var areUnsaved: Bool {
            layout.hasUnsavedChanges || layout.creation.isDraft || (layout.document != nil && layout.url == nil)
                || workspace.draft?.hasChanges == true || workspace.pending != nil
        }
    }

    private(set) var window: NSWindow?
    private(set) var drafts: Drafts?
    private var place: NSRect?
    private let idle: IdleRelease
    private let screens: () -> [NSRect]
    private let makeDrafts: () -> Drafts
    private let releasePipeline: () -> Void

    init(screens: @escaping () -> [NSRect] = { NSScreen.screens.map(\.visibleFrame) }, idle: IdleRelease = IdleRelease(),
         makeDrafts: @escaping () -> Drafts = { Drafts() },
         releasePipeline: @escaping () -> Void = { LayoutWheelLiquidPresenter.releaseUnusedPipeline() }) {
        self.screens = screens
        self.idle = idle
        self.makeDrafts = makeDrafts
        self.releasePipeline = releasePipeline
    }

    /// Brings the window to the front, or shows a new one where the last one closed.
    func show(present: (NSWindow, _ created: Bool) -> Void = { SettingsWindowChrome.present($0, created: $1) },
              make: (Drafts) -> NSWindow) {
        idle.cancel()
        // A place on a display that is gone counts as none.
        if let window { return present(window, !window.isVisible && !canBeMoved(at: window.frame)) }
        let drafts = self.drafts ?? makeDrafts()
        self.drafts = drafts
        let window = make(drafts)
        self.window = window
        if let place, canBeMoved(at: place) {
            window.setFrame(place, display: false)
            present(window, false)
        } else {
            present(window, true)
        }
    }

    /// True when enough of the title bar is on a screen to take hold of it.
    private func canBeMoved(at place: NSRect) -> Bool {
        let bar = NSRect(x: place.minX, y: place.maxY - 28, width: place.width, height: 28)
        return screens().contains { let part = $0.intersection(bar); return part.width >= 100 && part.height >= 14 }
    }

    /// Call from `windowWillClose`.
    func windowWillClose() {
        guard let window else { return }
        for sheet in window.sheets { window.endSheet(sheet) }
        // A number field stores its text when it loses the keyboard, in SwiftUI's next update.
        window.makeFirstResponder(nil)
        Task { window.contentView?.layoutSubtreeIfNeeded() }
        idle.start { [weak self] in self?.releaseIfClosed() }
    }

    private func releaseIfClosed() {
        guard let window, !window.isVisible else { return }
        place = window.frame
        // AppKit gives a frame name to one window at a time, and the next one needs it.
        window.setFrameAutosaveName("")
        window.delegate = nil
        window.contentViewController = nil
        self.window = nil
        if drafts?.areUnsaved != true { drafts = nil }
        DispatchQueue.main.async { [releasePipeline] in releasePipeline() }
    }
}
