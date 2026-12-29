// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit

extension WorkspacePrompt {
    static func restore(summary: String) -> WorkspacePrompt {
        let detail = summary + "\nBetterTile opens missing apps and puts your windows back. While it works, press Escape to stop it."
        let prompt = WorkspacePrompt("Restore your setup?", detail: detail, icon: "rectangle.stack", action: "Restore")
        prompt.cancelLabel = "Not Now"
        return prompt
    }
}

extension WorkspaceDialogPanel {
    func showLaunchOffer() {
        let pointer = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main {
            let area = screen.visibleFrame
            setFrameOrigin(NSPoint(x: area.midX - frame.width / 2, y: area.midY - frame.height / 2))
        }
        orderFrontRegardless()
    }
}
