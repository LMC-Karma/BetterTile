// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI
import UniformTypeIdentifiers

extension WorkspaceRuntime {
    func chooseWorkspaceSetup() {
        let panel = NSOpenPanel()
        panel.title = "Import Workspace Setup"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try model.savedLayoutActions.files.read(url)
            let setup = try WorkspaceSetup(data: data)
            try checkNames(setup)
            let prompt = Self.importPrompt(setup, keepsWorkspaces: keepsWorkspaces)
            guard present(prompt) == .alertFirstButtonReturn else { return }
            try importSetup(setup)
        } catch {
            let problem = WorkspacePrompt("Couldn’t import the setup", detail: error.localizedDescription,
                                          icon: "exclamationmark.triangle", action: "OK")
            problem.dismissible = false
            present(problem)
        }
    }

    static func importPrompt(_ setup: WorkspaceSetup, keepsWorkspaces: Bool) -> WorkspacePrompt {
        var detail = "Add Saved Layouts to your library. No desktops are created and no apps open."
        if !keepsWorkspaces && !setup.desktops.isEmpty {
            detail += " Choose Save Current Setup to keep these workspaces after you quit."
        }
        let prompt = WorkspacePrompt("Import workspace setup", detail: detail,
                                     icon: "square.and.arrow.down", action: "Import")
        let height = min(320, 80 + setup.desktops.count * 45 + setup.layouts.count * 64)
        prompt.accessory = AnyView(WorkspaceSetupPreview(setup: setup).frame(height: CGFloat(height)))
        return prompt
    }

    private func checkNames(_ setup: WorkspaceSetup) throws {
        let files = model.savedLayoutActions.files
        let layouts = try files.entries().compactMap { url in
            try? SavedLayoutValidator.decode(files.read(url)).name
        }
        let desktopNames = bindings.catalog.entries.map(\.name)
        func check(_ existing: [String], _ name: String) throws {
            guard !existing.contains(where: { $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame })
            else { throw SavedLayoutFileError(message: "“\(name)” already exists. Change its name in the setup file.") }
        }
        for layout in setup.layouts { try check(layouts, layout.name) }
        for desktop in setup.desktops { try check(desktopNames, desktop.name) }
    }

    func importSetup(_ setup: WorkspaceSetup) throws {
        try checkNames(setup)
        let files = model.savedLayoutActions.files
        var created: [(URL, Data)] = []
        var names: [String: String] = [:]
        let previous = bindings
        do {
            for layout in setup.layouts {
                let data = try SavedLayoutValidator.encode(layout)
                let url = try files.create(data)
                created.append((url, data))
                names[layout.name] = url.lastPathComponent
            }
            for desktop in setup.desktops {
                var entry = WorkspaceCatalog.Entry(name: desktop.name, remindAtSignIn: desktop.remindAtSignIn,
                                                   defaultMode: desktop.defaultMode)
                if let layout = desktop.layout {
                    guard let file = names[layout], entry.setDefaultLayoutFile(file, in: Set(names.values)) else {
                        throw SavedLayoutFileError(message: "Check the default layout for “\(desktop.name)”.")
                    }
                }
                bindings.addUnbound(entry)
            }
            guard setup.desktops.isEmpty || saveWorkspaces() else {
                throw SavedLayoutFileError(message: model.statusMessage ?? "Check the workspaces file.")
            }
        } catch {
            bindings = previous
            var incomplete = false
            for (url, data) in created {
                do { try files.delete(url, expected: data) } catch { incomplete = true }
            }
            model.savedLayoutActions.reload()
            if incomplete { throw SavedLayoutFileError(message: "Check your Saved Layouts. Some files changed during import and were kept.") }
            throw error
        }
        model.savedLayoutActions.reload()
        model.statusMessage = "Imported \(created.count) layouts and \(setup.desktops.count) workspaces."
    }
}

private struct WorkspaceSetupPreview: View {
    let setup: WorkspaceSetup

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if !setup.desktops.isEmpty {
                    Text("Desktop Workspaces").font(.headline)
                    ForEach(setup.desktops, id: \.name) { desktop in
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(desktop.name).fontWeight(.medium)
                                Text([desktop.defaultMode?.mode.title ?? "App default", desktop.layout,
                                      desktop.remindAtSignIn ? "Remind me at sign-in" : nil]
                                    .compactMap { $0 }.joined(separator: " · "))
                                    .foregroundStyle(.primary.opacity(0.85))
                            }
                        } icon: {
                            Image(systemName: "desktopcomputer").foregroundStyle(.tint)
                        }
                    }
                    Divider()
                }
                Text("Saved Layouts").font(.headline)
                ForEach(setup.layouts, id: \.name) { layout in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(layout.name).fontWeight(.medium)
                            Text(summary(layout)).foregroundStyle(.primary.opacity(0.85))
                            Text(layout.slots.compactMap { slot -> String? in
                                if case let .app(bundle) = slot.prefer.first { return bundle }
                                return nil
                            }.joined(separator: ", ")).font(.caption).textSelection(.enabled)
                        }
                    } icon: {
                        Image(systemName: layout.mode == .tabbed ? "square.on.square" : "rectangle.split.2x1")
                            .foregroundStyle(.tint)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }

    private func summary(_ layout: SavedLayoutDocument) -> String {
        var text = "Tabs"
        if case let .split(_, ratios, _)? = layout.layout {
            let widths = ratios.map { "\(Int(($0 * 100).rounded()))%" }
            text = Set(ratios).count == 1 ? "Equal columns" : "Columns · " + widths.joined(separator: " / ")
        }
        return text + (layout.keepForNewWindows ? " · Follow new windows" : "")
    }
}
