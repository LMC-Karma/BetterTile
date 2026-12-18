// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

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
    var keep: Bool
    var follow: Bool
    var signIn: SignIn

    init(desktop: SavedLayoutDesktop, entry: WorkspaceCatalog.Entry?, navigation: DesktopNavigation?,
         position: WorkspaceReservation?, originalPosition: WorkspaceReservation?,
         saved: Bool, following: Bool, paused: Bool) {
        self.desktop = desktop
        self.entry = entry
        self.navigation = navigation
        self.position = position
        self.originalPosition = originalPosition
        self.alreadySaved = saved
        self.wasFollowing = following
        self.paused = paused
        keep = saved
        follow = following
        signIn = originalPosition.map(SignIn.reconnect) ?? (entry?.remindAtSignIn == true ? .remind : .off)
    }

    func prompt(names: [String], layouts: [SavedLayoutActionEntry], suggestedFile: String?,
                storageAvailable: Bool, login: LaunchAtLoginState, displayName: String? = nil) -> WorkspacePrompt {
        let prompt = WorkspacePrompt(entry == nil ? "Name this desktop" : "Workspace Continuity",
            detail: entry == nil
                ? "Name this desktop so you can return to it. You can add a default layout now or later."
                : "Choose what to remember. You decide when to apply a layout or restore your windows.",
            icon: "rectangle.3.group", action: "Save")
        prompt.name = entry?.name ?? ""
        prompt.existingNames = names
        prompt.layouts = layouts
        prompt.defaultFile = suggestedFile ?? entry?.defaultLayoutFile
        prompt.accessory = AnyView(ContinuityControls(settings: self, storageAvailable: storageAvailable,
                                                     login: login, displayName: displayName))
        return prompt
    }
}

private struct ContinuityControls: View {
    @Bindable var settings: WorkspaceContinuitySettings
    let storageAvailable: Bool
    let login: LaunchAtLoginState
    let displayName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Keep arrangement updated", isOn: $settings.follow)
                caption(settings.paused && settings.follow
                    ? "Paused until you choose Remember Arrangement or Restore Arrangement."
                    : "Remember new positions as you move or resize these windows.")
            }
            if storageAvailable {
                VStack(alignment: .leading, spacing: 4) {
                    if settings.alreadySaved {
                        Label("Workspaces saved on this Mac", systemImage: "checkmark.circle")
                    } else {
                        Toggle("Keep workspaces on this Mac", isOn: $settings.keep)
                    }
                    caption("Saves workspace names, default layouts, apps and window positions. Never saves window titles or pictures.")
                }
                Divider()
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
                .disabled(!settings.keep)
                caption(signInDetail)
                    .frame(minHeight: 80, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    private func caption(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.primary.opacity(0.86))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
