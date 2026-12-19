// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import Observation
import SwiftUI

/// A draft has no authority to visit a desktop, launch an app or apply a
/// layout. The saved position and the live desktop are different identities.
@MainActor @Observable final class WorkspaceContinuitySettings {
    enum SignIn: Hashable {
        case off
        case remind
        case reconnect(WorkspaceReservation)
    }

    let desktop: SavedLayoutDesktop
    let entry: WorkspaceCatalog.Entry?
    let navigation: DesktopNavigation?
    let position: WorkspaceReservation?
    let originalPosition: WorkspaceReservation?
    let alreadySaved: Bool
    let wasFollowing: Bool
    let paused: Bool
    let otherNames: [String]
    var name: String
    var defaultFile: String?
    var keep: Bool
    var follow: Bool
    var signIn: SignIn

    init(desktop: SavedLayoutDesktop, entry: WorkspaceCatalog.Entry?, navigation: DesktopNavigation?,
         position: WorkspaceReservation?, originalPosition: WorkspaceReservation?,
         saved: Bool, following: Bool, paused: Bool, otherNames: [String]) {
        self.desktop = desktop
        self.entry = entry
        self.navigation = navigation
        self.position = position
        self.originalPosition = originalPosition
        self.alreadySaved = saved
        self.wasFollowing = following
        self.paused = paused
        self.otherNames = otherNames
        name = entry?.name ?? ""
        defaultFile = entry?.defaultLayoutFile
        keep = saved
        follow = following
        signIn = originalPosition.map(SignIn.reconnect) ?? (entry?.remindAtSignIn == true ? .remind : .off)
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var nameProblem: String? { WorkspacePrompt.nameProblem(name, existingNames: otherNames) }
    var hasChanges: Bool {
        let original = originalPosition.map(SignIn.reconnect) ?? (entry?.remindAtSignIn == true ? .remind : .off)
        return trimmedName != (entry?.name ?? "") || defaultFile != entry?.defaultLayoutFile
            || follow != wasFollowing || keep != alreadySaved || (keep && signIn != original)
    }

    var desktopTitle: String {
        if let navigation, let index = navigation.order.firstIndex(of: desktop.spaceID) {
            return "Desktop \(index + 1)"
        }
        return "Current desktop"
    }
}

/// Lives with the Settings window, like the Saved Layout editor. Back, Forward
/// and sidebar searches must not drop a name or attach it to a different Space.
@MainActor @Observable final class WorkspaceSettingsEditor {
    var draft: WorkspaceContinuitySettings?
    var pending: WorkspaceContinuitySettings?
    var error: String?
    var saved = false

    static func displayChoices(in runtime: WorkspaceRuntime) -> [(id: DisplayID, name: String)] {
        let screens = runtime.model.workspaceDisplays()
        let labels = screens.map { savedLayoutDisplayName($0.id, among: screens, lookup: runtime.displayName) }
        let counts = Dictionary(grouping: labels, by: { $0 })
        return screens.enumerated().map { index, screen in
            let name = labels[index]
            return (screen.id, counts[name]?.count == 1 ? name : "\(name) \(index + 1)")
        }
    }

    func open(_ next: WorkspaceContinuitySettings) {
        guard let current = draft, current.hasChanges else { replace(with: next); return }
        if current.desktop == next.desktop && current.entry == next.entry {
            if next.defaultFile != next.entry?.defaultLayoutFile { current.defaultFile = next.defaultFile }
            pending = nil
        } else {
            pending = next
        }
    }

    func replace(with next: WorkspaceContinuitySettings?) {
        draft = next
        pending = nil
        error = nil
        saved = false
    }

    func save(in runtime: WorkspaceRuntime) {
        guard let draft, !draft.trimmedName.isEmpty, draft.nameProblem == nil, pending == nil else { return }
        if let problem = runtime.saveContinuity(draft, name: draft.trimmedName, defaultFile: draft.defaultFile) {
            error = problem
            return
        }
        replace(with: runtime.continuitySettings(on: draft.desktop.displayID))
        saved = true
    }
}

struct WorkspaceSettingsPage: View {
    let runtime: WorkspaceRuntime
    let editor: WorkspaceSettingsEditor
    @State private var displays: [(id: DisplayID, name: String)] = []
    @State private var display: DisplayID?
    @State private var confirmForget = false
    @State private var login = SystemLaunchAtLogin.shared.state

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsSpacing.s5) {
                if let pending = editor.pending {
                    NoticeBanner(.warning, title: "You have unsaved changes",
                        message: "Discard them to open \(pending.desktopTitle)?",
                        action: .init(title: "Discard and Open") {
                            editor.replace(with: pending)
                            display = pending.desktop.displayID
                        }, secondaryAction: .init(title: "Keep Editing") { editor.pending = nil })
                }
                if let error = editor.error {
                    NoticeBanner(.problem, title: "Couldn’t save this workspace", message: error,
                                 action: .init(title: "Reload") { load(display) })
                }
                if runtime.model.hasAccessibilityPermission {
                    workspace
                } else {
                    NoticeBanner(.info, title: "Allow Accessibility to set up a workspace",
                        message: "BetterTile needs access to identify this desktop and its windows.",
                        action: .init(title: "General") { runtime.model.requestedSettingsDestination = .general })
                }
            }
            .padding(SettingsSpacing.s6)
        }
        .font(SettingsFont.body)
        .onAppear { refresh() }
        .onChange(of: runtime.model.hasAccessibilityPermission) { refresh() }
        .onChange(of: runtime.model.isStabilizingSpace || runtime.model.isHoldingDisplayChange) { _, waiting in
            if !waiting { refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login = SystemLaunchAtLogin.shared.state
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)) { _ in
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            refresh()
        }
    }

    @ViewBuilder private var workspace: some View {
        SettingsGroup(editor.draft?.desktopTitle ?? "Current desktop",
                      aside: displays.count == 1 ? displays.first?.name : nil) {
            if displays.count > 1 {
                SettingsRow("Display", caption: "Each display can have its own desktops.") {
                    Picker("Display", selection: Binding(get: { editor.draft?.desktop.displayID ?? display },
                                                        set: { load($0) })) {
                        Text("Choose a display").tag(DisplayID?.none)
                        ForEach(displays, id: \.id) { item in
                            Text(item.name).tag(Optional(item.id))
                        }
                    }
                    .labelsHidden().frame(width: 224, alignment: .trailing)
                    .disabled(editor.draft?.hasChanges == true)
                }
            }
            if let draft = editor.draft {
                WorkspaceIdentityRows(settings: draft, layouts: runtime.model.savedLayoutActions.entries)
            } else {
                SettingsRow("Choose a desktop", caption: "Switch to a regular macOS desktop, then try again.") {
                    Button("Try Again") { refresh() }
                }
            }
        }

        if let draft = editor.draft {
            ContinuityControls(settings: draft, storageAvailable: runtime.hasWorkspaceStore,
                               login: login, displayName: displays.first { $0.id == draft.desktop.displayID }?.name)
            HStack {
                if editor.saved && !draft.hasChanges {
                    Label("Workspace saved", systemImage: "checkmark.circle")
                        .foregroundStyle(SettingsColor.text2)
                } else if draft.hasChanges {
                    Text("Changes take effect when you save.").foregroundStyle(SettingsColor.text2)
                }
                Spacer()
                Button("Revert") { load(draft.desktop.displayID) }
                    .disabled(!draft.hasChanges || editor.pending != nil)
                Button("Save Workspace") { editor.save(in: runtime) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!draft.hasChanges || draft.trimmedName.isEmpty || draft.nameProblem != nil || editor.pending != nil)
            }
            .padding(.horizontal, SettingsMetrics.groupEdgeInset)
            if draft.alreadySaved {
                SettingsGroup {
                    SettingsRow("Stored workspaces", caption: "Remove saved names and positions from this Mac. Your windows and Saved Layouts stay in place.") {
                        Button("Forget All…", role: .destructive) { confirmForget = true }
                            .disabled(draft.hasChanges)
                            .confirmationDialog("Forget all workspaces?", isPresented: $confirmForget) {
                                Button("Forget All", role: .destructive) {
                                    if runtime.setPersistence(false) { load(draft.desktop.displayID) }
                                    else { editor.error = "Couldn’t remove the saved workspaces. The existing file was kept." }
                                }
                            } message: {
                                Text("This removes workspace names, default layout choices and remembered arrangements. Your windows and Saved Layouts stay in place.")
                            }
                    }
                }
            }
        }
    }

    private func load(_ target: DisplayID?) {
        let draft = runtime.continuitySettings(on: target)
        display = draft?.desktop.displayID ?? target
        editor.replace(with: draft)
    }

    private func refresh() {
        guard !runtime.model.isStabilizingSpace, !runtime.model.isHoldingDisplayChange else { return }
        displays = WorkspaceSettingsEditor.displayChoices(in: runtime)
        guard editor.draft?.hasChanges != true else { return }
        let current = editor.draft?.desktop.displayID ?? display
        load(displays.contains { $0.id == current } ? current : nil)
    }
}

private struct WorkspaceIdentityRows: View {
    @Bindable var settings: WorkspaceContinuitySettings
    let layouts: [SavedLayoutActionEntry]

    var body: some View {
        SettingsRow("Workspace name", caption: settings.nameProblem ?? "An unnamed desktop keeps its number in Desktop Bar.") {
            TextField("Workspace name", text: $settings.name, prompt: Text(settings.desktopTitle))
                .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 224)
        }
        SettingsRow("Default layout", caption: "Choose a Saved Layout to use here. Apply it when you’re ready.") {
            Picker("Default layout", selection: $settings.defaultFile) {
                Text("None").tag(String?.none)
                if let file = settings.defaultFile, !layouts.contains(where: { $0.file == file }) {
                    Text("Unavailable layout").tag(Optional(file))
                }
                ForEach(layouts) { layout in
                    Text(layout.name).tag(Optional(layout.file))
                }
            }
            .labelsHidden().frame(width: 224, alignment: .trailing)
        }
    }
}

private struct ContinuityControls: View {
    @Bindable var settings: WorkspaceContinuitySettings
    let storageAvailable: Bool
    let login: LaunchAtLoginState
    let displayName: String?

    var body: some View {
        SettingsGroup("Workspace Continuity") {
            SettingsRow("Keep arrangement updated", caption: settings.paused && settings.follow
                ? "Paused until you choose Remember Arrangement or Restore Arrangement."
                : "Remember where these windows were after you move or resize them.") {
                Toggle("Keep arrangement updated", isOn: $settings.follow).labelsHidden().toggleStyle(.switch)
            }
            if storageAvailable {
                SettingsRow("Keep workspaces on this Mac", caption: "Saves names, defaults, apps and positions. Never saves window titles or pictures.") {
                    if settings.alreadySaved {
                        Label("Saved on this Mac", systemImage: "checkmark.circle").foregroundStyle(SettingsColor.text2)
                    } else {
                        Toggle("Keep workspaces on this Mac", isOn: $settings.keep).labelsHidden().toggleStyle(.switch)
                    }
                }
                SettingsRow("At sign-in", caption: signInDetail) {
                    Picker("At sign-in", selection: Binding(
                        get: { settings.keep ? settings.signIn : .off }, set: { settings.signIn = $0 }
                    )) {
                        Text("Do Nothing").tag(WorkspaceContinuitySettings.SignIn.off)
                        Text("Remind Me").tag(WorkspaceContinuitySettings.SignIn.remind)
                        if let previous = settings.originalPosition, previous != settings.position {
                            Text("Keep Desktop \(previous.position) on Saved Display")
                                .tag(WorkspaceContinuitySettings.SignIn.reconnect(previous))
                        }
                        if let position = settings.position {
                            Text("Reconnect to Desktop \(position.position)")
                                .tag(WorkspaceContinuitySettings.SignIn.reconnect(position))
                        }
                    }
                    .labelsHidden().frame(width: 224, alignment: .trailing)
                    .disabled(!settings.keep)
                }
            }
        }
    }

    private var signInDetail: String {
        guard settings.keep else { return "Save your workspaces on this Mac to reconnect a desktop or get a reminder." }
        let action: String
        switch settings.signIn {
        case .off:
            return settings.position == nil
                ? "Link this workspace yourself. Reconnecting needs a display with its own desktops."
                : "Choose a desktop for this workspace when you need it."
        case .remind:
            action = "Get a reminder to choose a desktop. No desktops are added."
        case let .reconnect(position):
            let display = position.display == settings.position?.display
                ? displayName.map { $0.count > 24 ? String($0.prefix(23)) + "…" : $0 } : nil
            action = "Use Desktop \(position.position) on \(display ?? "the saved display") even if you reorder desktops. BetterTile can add a missing desktop. It won’t open apps or move windows."
        }
        switch login {
        case .on: return action
        case .off: return action + " Turn on Launch at login in General."
        case .needsApproval: return action + " Allow BetterTile in Login Items."
        case .unavailable: return action + " Launch at login is unavailable."
        }
    }
}
