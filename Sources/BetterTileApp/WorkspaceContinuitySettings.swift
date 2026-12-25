// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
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
    let desktops: [DesktopBarItem]
    let arrangement: SavedLayoutDocument?

    /// Restore uses the mode in the remembered arrangement, even when the
    /// default mode or the linked Saved Layout has since changed.
    var arrangementSummary: String? {
        guard let arrangement else { return nil }
        let count = arrangement.slots.count
        let windows = count == 1 ? "1 window" : "\(count) windows"
        return "\(windows) · \(arrangement.mode.title) mode"
    }
    let position: WorkspaceReservation?
    let originalPosition: WorkspaceReservation?
    let alreadySaved: Bool
    let wasFollowing: Bool
    let paused: Bool
    let otherNames: [String]
    var name: String
    var defaultMode: WorkspaceDefaultMode?
    var defaultFile: String?
    var keep: Bool
    var follow: Bool
    var signIn: SignIn

    init(desktop: SavedLayoutDesktop, entry: WorkspaceCatalog.Entry?, navigation: DesktopNavigation?,
         position: WorkspaceReservation?, originalPosition: WorkspaceReservation?,
         saved: Bool, following: Bool, paused: Bool, otherNames: [String],
         desktops: [DesktopBarItem] = [], arrangement: SavedLayoutDocument? = nil) {
        self.desktop = desktop
        self.entry = entry
        self.navigation = navigation
        self.desktops = desktops
        self.arrangement = arrangement
        self.position = position
        self.originalPosition = originalPosition
        self.alreadySaved = saved
        self.wasFollowing = following
        self.paused = paused
        self.otherNames = otherNames
        name = entry?.customName ?? ""
        defaultMode = entry?.defaultMode
        defaultFile = entry?.defaultLayoutFile
        keep = saved
        follow = following
        signIn = originalPosition.map(SignIn.reconnect) ?? (entry?.remindAtSignIn == true ? .remind : .off)
    }

    /// The next launch would not find this desktop for its workspace. An
    /// unreadable position is not evidence of that.
    var linkIsTemporary: Bool {
        guard entry != nil else { return false }
        return !alreadySaved || originalPosition == nil || (position != nil && position != originalPosition)
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var nameProblem: String? { WorkspacePrompt.nameProblem(name, existingNames: otherNames) }
    var canKeepNumber: Bool {
        entry?.usesDesktopNumber == true || (entry == nil && defaultMode != nil)
    }
    var isHere: Bool { navigation.map { $0.current == desktop.spaceID } ?? true }
    var hasChanges: Bool {
        let original = originalPosition.map(SignIn.reconnect) ?? (entry?.remindAtSignIn == true ? .remind : .off)
        return trimmedName != (entry?.customName ?? "") || defaultFile != entry?.defaultLayoutFile
            || defaultMode != entry?.defaultMode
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
    private var submittedRevision: Int?

    var canSaveDefaults: Bool {
        guard let draft, pending == nil else { return false }
        return draft.hasChanges && (draft.canKeepNumber || !draft.trimmedName.isEmpty) && draft.nameProblem == nil
    }

    var canRestoreSetup: Bool { pending == nil && draft?.hasChanges != true && draft?.nameProblem == nil }
    var canSaveSetup: Bool { canRestoreSetup || canSaveDefaults }

    /// Acceptance starts a capture. Keep the draft until the runtime commits it,
    /// even if Settings shows a different page when the capture finishes.
    func saveSetup(revision: Int, save: (Int, WorkspaceContinuitySettings?) -> String?) {
        guard canSaveSetup else { return }
        let edits = canSaveDefaults ? draft : nil
        error = save(revision, edits)
        submittedRevision = error == nil && edits != nil ? revision : nil
    }

    /// Keep the revision shown when the user chose Restore Last.
    var restoreLastRevision: Int?

    /// Off and Ask apply at once. Restore Last waits for the disclosure.
    func chooseRestoreOnLaunch(_ choice: RestoreOnLaunch, current: RestoreOnLaunch, revision: Int,
                               apply: (RestoreOnLaunch) -> Void) {
        restoreLastRevision = nil
        guard choice != current else { return }
        if choice == .last { restoreLastRevision = revision } else { apply(choice) }
    }

    /// A save, reload or Forget Setup can finish while the disclosure is open.
    /// Confirm only the setup the user saw. `apply` returns the stored choice.
    func confirmRestoreLast(chosenAt expected: Int, revision: Int, eligible: Bool,
                            apply: (RestoreOnLaunch) -> RestoreOnLaunch) {
        restoreLastRevision = nil
        guard eligible, expected == revision else {
            error = "Your setup changed. Check it, then choose Restore Last again."
            return
        }
        if apply(.last) != .last {
            error = "Couldn’t turn on Restore Last. Save Current Setup, then try again."
        }
    }

    func refreshDraft(revision: Int, load: () -> WorkspaceContinuitySettings?) {
        guard pending == nil else { return }
        guard let draft, draft.hasChanges else { replace(with: load()); return }
        guard let submittedRevision, revision != submittedRevision,
              let current = load(), current.desktop == draft.desktop,
              current.name == draft.trimmedName, current.defaultMode == draft.defaultMode,
              current.defaultFile == draft.defaultFile else { return }
        replace(with: current)
    }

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
            if next.defaultFile != next.entry?.defaultLayoutFile {
                if current.defaultFile != current.entry?.defaultLayoutFile && current.defaultFile != next.defaultFile {
                    pending = next
                    return
                }
                current.defaultFile = next.defaultFile
            }
            pending = nil
        } else {
            pending = next
        }
    }

    func replace(with next: WorkspaceContinuitySettings?) {
        draft = next
        submittedRevision = nil
        pending = nil
        error = nil
        saved = false
    }

    func save(in runtime: WorkspaceRuntime) {
        guard canSaveDefaults, let draft else { return }
        if let problem = runtime.saveContinuity(draft, name: draft.trimmedName, defaultFile: draft.defaultFile) {
            error = problem
            return
        }
        replace(with: runtime.continuitySettings(on: draft.desktop.displayID, selecting: draft.desktop.spaceID))
        saved = true
    }
}

struct WorkspaceSettingsPage: View {
    let runtime: WorkspaceRuntime
    let editor: WorkspaceSettingsEditor
    @State private var displays: [(id: DisplayID, name: String)] = []
    @State private var display: DisplayID?
    @State private var forgetRevision: Int?
    @State private var login = SystemLaunchAtLogin.shared.state

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsSpacing.s5) {
                setupControls
                if let pending = editor.pending {
                    NoticeBanner(.warning, title: "You have unsaved changes",
                        message: "Discard them to open \(pending.desktopTitle)?",
                        action: .init(title: "Discard and Open") {
                            editor.replace(with: pending)
                            display = pending.desktop.displayID
                        }, secondaryAction: .init(title: "Keep Editing") { editor.pending = nil })
                        .disabled(runtime.setup.busy)
                }
                if let error = editor.error ?? runtime.setup.problem {
                    NoticeBanner(.problem, title: "Check your workspaces", message: error,
                                 action: editor.canRestoreSetup
                                    ? .init(title: "Reload") {
                                        if let error = runtime.reloadSetupIfChanged() { editor.error = error }
                                        else { reloadSelection() }
                                    }
                                    : .init(title: "Dismiss") { runtime.setup.problem = nil; editor.error = nil })
                        .disabled(runtime.setup.busy)
                }
                // Results of the menu commands stay readable here after their
                // Result pill is gone. The banner above shows its own text.
                if let message = runtime.model.statusMessage, message != editor.error ?? runtime.setup.problem {
                    StatusMessage(model: runtime.model).settingsRowTestHook("status")
                }
                if runtime.model.hasAccessibilityPermission {
                    workspace.disabled(runtime.setup.busy)
                } else {
                    NoticeBanner(.info, title: "Allow Accessibility to set up a workspace",
                        message: "BetterTile needs access to identify this desktop and its windows.",
                        action: .init(title: "General") { runtime.model.requestedSettingsDestination = .general })
                }
                if runtime.hasWorkspaceStore && (runtime.setup.summary != nil || runtime.keepsWorkspaces) {
                    forgetSetup
                }
            }
            .padding(SettingsSpacing.s6)
        }
        .font(SettingsFont.body)
        .onChange(of: runtime.setup.busy ? nil : runtime.setup.revision, initial: true) { _, revision in
            if revision != nil { refresh() }
        }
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

    private var setupControls: some View {
        let setup = runtime.setup
        let revision = setup.revision
        return SettingsGroup(searchTitle: "Setup") {
            if setup.busy {
                SettingsRow("Your setup", caption: setup.progress) {
                    HStack(spacing: SettingsSpacing.s3) {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { runtime.cancelSetup() }
                    }
                }
            } else if setup.choiceWhileUnreadable != nil {
                SettingsRow("Your setup", caption: "BetterTile couldn’t read the saved setup.") { EmptyView() }
            } else {
                let summary = setup.summary ?? "No setup saved yet."
                let detail = setup.summary == nil
                    ? "Save apps, positions and modes across all displays. BetterTile may visit desktops to check their windows."
                    : Self.restoreDetail
                ViewThatFits(in: .horizontal) {
                    SettingsRow("Your setup", caption: summary, valueCaption: detail) {
                        setupButtons(revision: revision)
                    }
                    .frame(idealWidth: 580)
                    VStack(alignment: .leading, spacing: 0) {
                        SettingsRow("Your setup", caption: summary, valueCaption: detail) { EmptyView() }
                        setupButtons(revision: revision)
                            .padding(.horizontal, SettingsMetrics.rowInset)
                            .padding(.bottom, SettingsMetrics.rowVerticalPadding)
                    }
                }
            }
            SettingsRow("Restore on Launch", caption: launchDetail) {
                if let paused = setup.choiceWhileUnreadable {
                    if paused == .off {
                        Text("Off").foregroundStyle(.secondary)
                    } else {
                        Button("Turn Off") { runtime.setRestoreOnLaunch(.off) }
                            .disabled(setup.busy)
                    }
                } else {
                    Picker("Restore on Launch", selection: Binding(
                        get: { setup.restoreOnLaunch },
                        set: { choice in
                            editor.chooseRestoreOnLaunch(choice, current: setup.restoreOnLaunch, revision: revision) {
                                runtime.setRestoreOnLaunch($0)
                            }
                        }
                    )) {
                        Text("Off").tag(RestoreOnLaunch.off)
                        Text("Ask to Restore").tag(RestoreOnLaunch.ask).disabled(!setup.hasExplicitSave)
                        Text("Restore Last").tag(RestoreOnLaunch.last).disabled(!setup.hasExplicitSave)
                    }
                    .labelsHidden().fixedSize()
                    .disabled(setup.busy || (!setup.hasExplicitSave && setup.restoreOnLaunch == .off))
                }
            }
            .confirmationDialog("Restore your last setup on launch?", isPresented: Binding(
                get: { editor.restoreLastRevision != nil }, set: { if !$0 { editor.restoreLastRevision = nil } }
            ), presenting: editor.restoreLastRevision) { expected in
                Button("Turn On Restore Last") {
                    editor.confirmRestoreLast(chosenAt: expected, revision: runtime.setup.revision,
                                              eligible: restoreLastEligible) {
                        runtime.setRestoreOnLaunch($0)
                        return runtime.setup.restoreOnLaunch
                    }
                }
                Button("Cancel", role: .cancel) { editor.restoreLastRevision = nil }
            } message: { _ in
                Text(Self.restoreLastDisclosure)
            }
        }
    }

    /// Checked when the user confirms, not when the picker draws.
    private var restoreLastEligible: Bool {
        !runtime.setup.busy && runtime.keepsWorkspaces && runtime.setup.hasExplicitSave && runtime.setupFileIsCurrent
    }

    static let restoreDetail = "Reopen missing apps and restore positions and modes. You choose between similar windows."

    /// Explain which actions still need review before storing Restore Last.
    static let restoreLastDisclosure = "When BetterTile opens, including at sign-in, it visits desktops and restores your last saved setup without asking. "
        + "It still asks before opening missing apps. "
        + "Quitting doesn’t save changes."

    private func setupButtons(revision: Int) -> some View {
        let hasSetup = runtime.setup.summary != nil
        let save = Button("Save Current Setup") {
            editor.saveSetup(revision: revision, save: runtime.saveCurrentSetup)
        }
        .disabled(!runtime.hasWorkspaceStore || !editor.canSaveSetup)
        .help("Save every connected display. BetterTile may briefly visit desktops to verify their windows.")
        let restore = Button("Restore Setup") {
            guard editor.canRestoreSetup else { return }
            editor.error = runtime.restoreSetup(revision: revision)
        }
        .disabled(!hasSetup || !editor.canRestoreSetup)
        .help("Restore all available desktops. You can cancel while BetterTile works.")
        return HStack(spacing: SettingsSpacing.s2) {
            if hasSetup && editor.canRestoreSetup {
                save
                restore.buttonStyle(.borderedProminent)
            } else {
                save.buttonStyle(.borderedProminent)
                restore
            }
        }
        .fixedSize()
        .disabled(!runtime.model.hasAccessibilityPermission || runtime.setup.busy)
    }

    private var launchDetail: String {
        if let paused = runtime.setup.choiceWhileUnreadable { return Self.unreadableLaunchDetail(paused) }
        return Self.launchDetail(runtime.setup.restoreOnLaunch, hasExplicitSave: runtime.setup.hasExplicitSave, login: login)
    }

    static func unreadableLaunchDetail(_ choice: RestoreOnLaunch) -> String {
        switch choice {
        case .last: "Restore Last is paused. If BetterTile can read the same setup at a later launch, it can restore it without asking."
        case .ask: "Ask to Restore is paused. BetterTile can offer a saved setup again when it can read the file."
        case .off: "Reload your setup to choose a launch option."
        }
    }

    /// Launch at login stays a separate General setting. The caption only says
    /// whether sign-in reaches the chosen behavior.
    static func launchDetail(_ choice: RestoreOnLaunch, hasExplicitSave: Bool, login: LaunchAtLoginState) -> String {
        guard hasExplicitSave else { return "Choose Save Current Setup first." }
        let action: String
        switch choice {
        case .off: return "Leave windows in place when BetterTile opens."
        case .ask: action = "BetterTile asks"
        case .last: action = "BetterTile restores your last save"
        }
        switch login {
        case .on: return "\(action) when you open it or sign in."
        case .off: return "\(action) when you open it. For sign-in, turn on Launch at login in General."
        case .needsApproval: return "\(action) when you open it. For sign-in, allow BetterTile in Login Items."
        case .unavailable: return "\(action) when you open it. Launch at login is unavailable."
        }
    }

    private var forgetSetup: some View {
        let revision = runtime.setup.revision
        return SettingsGroup(searchTitle: "Storage") {
            SettingsRow("Stored on this Mac", caption: "Forget the setup and all workspace names and defaults.") {
                Button("Forget Setup…", role: .destructive) { forgetRevision = revision }
                    .disabled(runtime.setup.busy || !editor.canRestoreSetup)
                    .confirmationDialog("Forget this setup?", isPresented: Binding(
                        get: { forgetRevision != nil }, set: { if !$0 { forgetRevision = nil } }
                    ), presenting: forgetRevision) { expected in
                        Button("Forget Setup", role: .destructive) {
                            guard editor.canRestoreSetup, !runtime.setup.busy, expected == runtime.setup.revision else {
                                editor.error = "The setup changed. Check it before trying again."
                                return
                            }
                            if runtime.setPersistence(false) { reloadSelection() }
                            else { editor.error = "Couldn’t forget this setup. The existing file was kept." }
                        }
                    } message: { _ in
                        Text("This removes all workspace names, defaults, layout links and saved window positions. Your windows and Saved Layouts stay in place.")
                    }
            }
        }
    }

    @ViewBuilder private var workspace: some View {
        SettingsGroup("Desktops", aside: displays.count == 1 ? displays.first?.name : nil) {
            if displays.count > 1 {
                SettingsRow("Display", caption: "Choose the screen whose desktops you want to edit.") {
                    Picker("Display", selection: Binding(get: { editor.draft?.desktop.displayID ?? display },
                                                        set: { selectDisplay($0) })) {
                        Text("Choose a display").tag(DisplayID?.none)
                        ForEach(displays, id: \.id) { item in
                            Text(item.name).tag(Optional(item.id))
                        }
                    }
                    .labelsHidden().frame(width: 224, alignment: .trailing)
                }
            }
            if let draft = editor.draft {
                if !draft.desktops.isEmpty {
                    WorkspaceDesktopMap(runtime: runtime, draft: draft) { select($0, from: draft) }
                }
                if draft.isHere {
                    SettingsRow("You’re on \(draft.desktopTitle)", searchTitle: "Choose a desktop", caption: draft.desktops.count > 1
                        ? "Choose a desktop to edit its workspace. You’ll stay here until you choose Go."
                        : "Give this desktop a name and choose how its windows should open.") {
                        if let mode = runtime.model.activeMode(for: draft.desktop.displayID) {
                            Label(mode.title, systemImage: "rectangle.on.rectangle")
                                .foregroundStyle(SettingsColor.text2)
                        }
                    }
                } else {
                    SettingsRow("Editing \(draft.desktopTitle)", searchTitle: "Choose a desktop", caption: locationDetail(draft)) {
                        Button("Go to \(draft.desktopTitle)") { runtime.goToDesktop(draft) }
                            .disabled(draft.hasChanges || editor.pending != nil)
                    }
                }
            } else {
                SettingsRow("Choose a desktop", caption: "Switch to a regular macOS desktop, then try again.") {
                    Button("Try Again") { refresh() }
                }
            }
        }

        if let draft = editor.draft {
            SettingsGroup("Workspace") {
                if draft.isHere, draft.entry == nil, !runtime.unpairedWorkspaces.isEmpty {
                    SettingsRow("Saved workspace", caption: "Connect its name and defaults to this desktop. Your windows stay where they are.") {
                        Menu("Connect Workspace…") {
                            ForEach(runtime.unpairedWorkspaces, id: \.id) { entry in
                                Button(entry.name) {
                                    if runtime.reconnect(entry, to: draft) { reloadSelection() }
                                    else { editor.error = "The desktop or workspace changed. Reload the map to continue." }
                                }
                            }
                        }
                        .fixedSize().disabled(draft.hasChanges || editor.pending != nil)
                    }
                }
                WorkspaceIdentityRows(settings: draft, layouts: runtime.model.savedLayoutActions.entries,
                                      layoutsAreOff: !runtime.model.savedLayoutsEnabled,
                                      appMode: runtime.model.configuration.defaultLayoutMode.availableMode)
            } footer: {
                if draft.linkIsTemporary && !draft.hasChanges {
                    GroupFooter(help: WorkspaceRuntime.linkNote).settingsRowTestHook("temporary link")
                }
            }

            if draft.hasChanges {
                HStack {
                    Text(draft.trimmedName.isEmpty && !draft.canKeepNumber
                        ? "Enter a name to keep these changes, or revert them."
                        : draft.alreadySaved
                            ? "Done updates this workspace without replacing the saved window positions."
                            : "Done keeps these changes until you quit. Save Current Setup keeps them on this Mac.")
                    .font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Revert") { reloadSelection() }.disabled(editor.pending != nil)
                    Button("Done") { editor.save(in: runtime) }.disabled(!editor.canSaveDefaults)
                }
                .padding(.horizontal, SettingsMetrics.groupEdgeInset)
            }

            if let entry = draft.entry, draft.isHere {
                SettingsGroup("On this desktop") {
                    let mode = (entry.defaultMode?.mode ?? runtime.model.configuration.defaultLayoutMode).availableMode
                    let current = runtime.model.activeMode(for: draft.desktop.displayID)
                    SettingsRow("Window mode", caption: current.map { "Currently using \($0.title)." } ?? "Use the default mode on this desktop now.") {
                        Button("Use \(mode.title) Now") { editor.error = runtime.perform(.useMode, for: draft) }
                            .disabled(current == mode)
                    }
                    if let file = entry.defaultLayoutFile,
                       let layout = runtime.model.savedLayoutActions.entries.first(where: { $0.file == file }) {
                        SettingsRow(layout.name, searchTitle: "Apply Layout", caption: "Arrange open windows in \(layout.document.mode.title) mode.") {
                            Button("Apply Layout") { editor.error = runtime.perform(.applyLayout, for: draft) }
                        }
                    }
                }
                .disabled(draft.hasChanges || editor.pending != nil)
            }
        }
    }

    private func locationDetail(_ draft: WorkspaceContinuitySettings) -> String {
        if draft.hasChanges { return "Choose Done or Revert before switching." }
        if let here = draft.desktops.first(where: \.current) { return "You’re still on Desktop \(here.number)." }
        return "You’re editing a different desktop."
    }

    private func selectDisplay(_ target: DisplayID?) {
        if let next = runtime.continuitySettings(on: target) {
            editor.open(next)
            display = editor.draft?.desktop.displayID
        } else if editor.draft?.hasChanges != true { load(target) }
    }

    private func select(_ id: NativeSpaceID, from draft: WorkspaceContinuitySettings) {
        guard id != draft.desktop.spaceID else { return }
        guard let next = runtime.continuitySettings(on: draft.desktop.displayID, selecting: id, in: draft.navigation)
        else { editor.error = "The desktop order changed. Reload the map to continue."; return }
        editor.open(next)
    }

    private func reloadSelection() {
        guard let draft = editor.draft else { load(display); return }
        load(draft.desktop.displayID, selecting: draft.desktop.spaceID)
    }

    private func selection(_ target: DisplayID?, selecting space: NativeSpaceID?) -> WorkspaceContinuitySettings? {
        var draft = runtime.continuitySettings(on: target, selecting: space)
        if draft == nil, space != nil { draft = runtime.continuitySettings(on: target) }
        if draft == nil, target == nil, let first = displays.first { draft = runtime.continuitySettings(on: first.id) }
        return draft
    }

    private func load(_ target: DisplayID?, selecting space: NativeSpaceID? = nil) {
        editor.replace(with: selection(target, selecting: space))
        display = editor.draft?.desktop.displayID ?? target
    }

    private func refresh() {
        guard !runtime.setup.busy, !runtime.model.isStabilizingSpace, !runtime.model.isHoldingDisplayChange else { return }
        displays = WorkspaceSettingsEditor.displayChoices(in: runtime)
        let current = editor.draft?.desktop.displayID ?? display
        let connected = displays.contains { $0.id == current }
        editor.refreshDraft(revision: runtime.setup.revision) {
            selection(connected ? current : nil, selecting: connected ? editor.draft?.desktop.spaceID : nil)
        }
        display = editor.draft?.desktop.displayID ?? (connected ? current : nil)
    }
}

private struct WorkspaceDesktopMap: View {
    let runtime: WorkspaceRuntime
    let draft: WorkspaceContinuitySettings
    let select: (NativeSpaceID) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: SettingsSpacing.s2, alignment: .top)],
                  alignment: .leading, spacing: SettingsSpacing.s2) {
            ForEach(draft.desktops) { item in
                let saved = runtime.savedDesktop(item.desktop)
                let mode = (saved?.mode ?? item.mode)?.availableMode
                let detail = saved.map { summary($0.document?.slots.count ?? 0) } ?? mode?.title ?? "App default"
                PictureChoice(item.mapTitle, detail: detail, badge: item.current ? "Here" : nil,
                              isSelected: item.desktop == draft.desktop, thumbnailHeight: 62,
                              action: { select(item.id) }) {
                    ZStack {
                        if let document = saved?.document {
                            SavedLayoutMenuThumbnail(document: document)
                        } else if saved != nil || item.frames.isEmpty, let mode {
                            LayoutGlyphView(.mode(mode), size: 40)
                                .foregroundStyle(item.desktop == draft.desktop ? Color.accentColor : SettingsColor.text2)
                        } else if item.frames.isEmpty {
                            Image(systemName: "macwindow").font(.system(size: 30, weight: .light))
                                .foregroundStyle(SettingsColor.text2)
                        } else {
                            DesktopDiagram(screen: item.screen, frames: item.frames, small: true)
                                .padding(7)
                        }
                    }.accessibilityHidden(true)
                }
                .help(saved.map { "\(item.label) · Saved in \($0.mode.title) mode · \(detail)" } ?? item.label)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .padding(SettingsRadius.group - SettingsRadius.tile)
    }

    private func summary(_ count: Int) -> String {
        switch count {
        case 0: "Empty"
        case 1: "1 window"
        default: "\(count) windows"
        }
    }
}

extension DesktopBarItem {
    var mapTitle: String {
        let numbered = "Desktop \(number)"
        guard let name, name != numbered, !name.hasPrefix(numbered + " · Display ") else { return numbered }
        return "\(number). \(name)"
    }
}

private struct WorkspaceIdentityRows: View {
    @Bindable var settings: WorkspaceContinuitySettings
    let layouts: [SavedLayoutActionEntry]
    /// The library is not read, so the row keeps the link and offers no choice.
    let layoutsAreOff: Bool
    let appMode: LayoutMode

    private var layoutDetail: String {
        if layoutsAreOff { return "Saved Layouts is off." + (settings.defaultFile == nil ? "" : " This desktop keeps its layout.") }
        guard let file = settings.defaultFile else { return "Optional preset for arranging open windows." }
        guard let layout = layouts.first(where: { $0.file == file }) else { return "This layout is unavailable. Choose another or select None." }
        return "Apply Layout uses \(layout.document.mode.title) mode. It leaves the saved setup unchanged."
    }

    var body: some View {
        SettingsRow("Workspace name", caption: settings.nameProblem ?? "An unnamed desktop keeps its number in Desktop Bar.") {
            TextField("Workspace name", text: $settings.name, prompt: Text(settings.desktopTitle))
                .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 224)
        }
        SettingsRow("Default window mode", caption: "Used for new sessions. Restore Setup uses the mode you captured.") {
            Picker("Default window mode", selection: $settings.defaultMode) {
                Text("App default (\(appMode.title))").tag(WorkspaceDefaultMode?.none)
                ForEach(WorkspaceDefaultMode.allCases, id: \.self) { choice in
                    Label {
                        Text(choice.mode.title)
                    } icon: {
                        Image(nsImage: LayoutGlyph.mode(choice.mode).templateImage(canvasSize: LayoutModePicker.glyphSize))
                    }
                    .tag(Optional(choice))
                }
            }
            .labelsHidden().frame(width: 224, alignment: .trailing)
        }
        SettingsRow("Saved Layout", caption: layoutDetail) {
            Picker("Saved Layout", selection: $settings.defaultFile) {
                Text("None").tag(String?.none)
                if let file = settings.defaultFile, !layouts.contains(where: { $0.file == file }) {
                    Text(layoutsAreOff ? "Linked layout" : "Unavailable layout").tag(Optional(file))
                }
                ForEach(layouts) { layout in
                    Text(layout.name).tag(Optional(layout.file))
                }
            }
            .labelsHidden().frame(width: 224, alignment: .trailing)
            .disabled(layoutsAreOff)
        }
    }
}
