// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// Only these explicit actions can leave the fast switching path.
/// A hidden app has no trustworthy live window list.
@MainActor enum OtherWindow {
    case minimized(WindowSnapshot, SavedLayoutDesktop, visit: DesktopNavigation? = nil)
    case hidden(NSRunningApplication)
    case fullScreen(WindowSnapshot)

    static func prompt(_ choices: [Self], displayNames: () -> [DisplayID: String] = { [:] }) -> WorkspacePrompt {
        let prompt = WorkspacePrompt("Other Windows",
            detail: "Choose a window to restore on its desktop. Showing a hidden app reveals all its windows.",
            icon: "macwindow.on.rectangle", action: "Restore")
        var applications: [Int32: (String, NSImage?)] = [:]
        var names: [DisplayID: String]?
        prompt.choices = choices.map { choice in
            switch choice {
            case .hidden(let app):
                return .init(title: app.localizedName ?? "Hidden app", detail: "Hidden · Show the whole app",
                             image: app.icon, action: "Show App")
            case .minimized(let window, _, _), .fullScreen(let window):
                let pid = window.processIdentifier
                if applications[pid] == nil {
                    let app = RunningApplicationLookup.application(processIdentifier: pid)
                    let verified = app?.bundleIdentifier == window.bundleIdentifier ? app : nil
                    let name = verified?.localizedName ?? window.bundleIdentifier?.components(separatedBy: ".").last ?? "Window"
                    applications[pid] = (name, verified?.icon)
                }
                let (name, image) = applications[pid] ?? ("Window", nil)
                let title = window.title.isEmpty ? name : window.title
                if case .fullScreen = choice {
                    return .init(title: title, detail: name + " · Full Screen", image: image, action: "Mission Control")
                }
                if case let .minimized(_, target, proof?) = choice,
                   let index = proof.order.firstIndex(of: target.spaceID) {
                    if names == nil { names = displayNames() }
                    let display = names?[target.displayID].map { " · " + $0 } ?? ""
                    return .init(title: title, detail: "Desktop \(index + 1)" + display + " · " + name,
                                 image: image, action: "Restore There")
                }
                return .init(title: title, detail: name + " · Minimized", image: image, action: "Restore Window")
            }
        }
        prompt.canSubmit = !choices.isEmpty
        return prompt
    }
}

struct OtherWindowsButton: View {
    let perform: () -> Void

    var body: some View {
        Button(action: perform) {
            Image(systemName: "ellipsis.circle").font(.system(size: 16, weight: .medium))
                .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Other Windows")
        .help("Show minimized windows, hidden apps and full-screen windows")
    }
}
