// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// Only these explicit actions can leave the fast switching path.
/// A hidden app has no trustworthy live window list.
@MainActor enum OtherWindow {
    case minimized(WindowSnapshot, SavedLayoutDesktop, asOf: UInt64, visit: DesktopNavigation? = nil)
    case hidden(NSRunningApplication)
    case fullScreen(WindowSnapshot, space: NativeSpaceID, source: WorkspaceObservation)

    struct MenuLabel {
        let title: String
        let detail: String
        let image: NSImage?
    }

    static func labels(_ choices: [Self], fromDock: Bool = false,
                       displayName: (DisplayID) -> String? = { _ in nil }) -> [MenuLabel] {
        var applications: [Int32: (String, NSImage?)] = [:]
        return choices.map { choice in
            switch choice {
            case .hidden(let app):
                return .init(title: "Show \(app.localizedName ?? "Hidden App")", detail: "All windows", image: app.icon)
            case .minimized(let window, _, _, _), .fullScreen(let window, _, _):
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
                    return .init(title: "Switch to “\(title)”", detail: name + " · Full Screen", image: image)
                }
                let action = fromDock ? "Restore & Focus" : "Restore"
                if case let .minimized(_, target, _, proof?) = choice,
                   let index = proof.order.firstIndex(of: target.spaceID) {
                    let display = displayName(target.displayID).map { " · " + $0 } ?? ""
                    return .init(title: "\(action) “\(title)”", detail: "Desktop \(index + 1)" + display + " · " + name,
                                 image: image)
                }
                return .init(title: "\(action) “\(title)”", detail: name + " · Minimized", image: image)
            }
        }
    }
}

/// A Dock app with only minimized, hidden or full-screen windows can
/// offer the same explicit actions directly, without a second picker.
struct OtherWindowActions: View {
    let labels: [OtherWindow.MenuLabel]
    let choose: (Int) -> Void
    var height: CGFloat { 16 + CGFloat(min(labels.count, 5)) * 46 }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(labels.indices, id: \.self) { index in
                    let label = labels[index]
                    Button { choose(index) } label: {
                        HStack(spacing: 9) {
                            if let image = label.image {
                                Image(nsImage: image).resizable().frame(width: 28, height: 28)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(label.title).fontWeight(.medium)
                                Text(label.detail).font(.callout).opacity(0.8)
                            }
                            .lineLimit(1).truncationMode(.middle)
                        }
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(DockButtonStyle(radius: 12))
                    .help(label.title + "\n" + label.detail)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .padding(8)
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
        .accessibilityLabel("Window actions and settings")
        .help("Window actions and settings")
    }
}
