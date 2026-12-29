// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI

struct SavedLayoutWindowChoiceList: View {
    let appName: String
    let windows: [WindowSnapshot]
    let sources: [DisplayID: String]
    var chosen: WindowID? = nil
    let choose: (WindowID) -> Void

    var instruction: String {
        if sources.count == 1, let name = sources.values.first { return "Choose the window to move from \(name)." }
        return sources.isEmpty ? "Choose the window for this pane." : "Choose the window to move into this pane."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(appName) · \(windows.count) windows")
                .font(SettingsFont.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Text(instruction).fixedSize(horizontal: false, vertical: true)
                .font(SettingsFont.caption).foregroundStyle(PickerText.secondary)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(windows, id: \.id) { window in
                        let selected = chosen == window.id
                        PickerMaterialRow(selected: selected, action: { choose(window.id) }) {
                            Image(systemName: "macwindow")
                        } content: {
                            Text(window.title.isEmpty ? "Untitled window" : window.title)
                                .lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if sources.count > 1, let name = sources[window.displayID] {
                                Text(name).font(SettingsFont.caption).lineLimit(1).truncationMode(.middle)
                                    .frame(maxWidth: 100, alignment: .trailing)
                            }
                            if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                        }
                    }
                }
            }.frame(height: CGFloat(min(windows.count, 8)) * PickerMaterial.rowHeight)
        }.font(SettingsFont.body).padding(16).frame(width: 340)
    }
}
