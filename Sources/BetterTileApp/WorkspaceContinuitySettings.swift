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

    /// What Restore Setup uses for this desktop. The default mode, the linked Saved Layout
    /// and the windows that are open now do not change it.
    func savedContents(in runtime: WorkspaceRuntime) -> WorkspaceSavedContents {
        if runtime.setup.unreadable { return .unreadable }
        // An earlier version saved single desktops without their own mode. Restore Setup uses them until the next save.
        let earlier = runtime.setup.hasExplicitSave ? nil : arrangement.map { (mode: $0.mode, document: Optional($0)) }
        guard let saved = runtime.savedDesktop(desktop) ?? earlier else {
            return runtime.setup.summary == nil ? .nothingSaved : .notLinked
        }
        return .init(mode: saved.mode, document: saved.document) { runtime.model.savedLayoutApplier?.application($0)?.name }
    }
    let position: WorkspaceReservation?
    let originalPosition: WorkspaceReservation?
    let alreadySaved: Bool
    let wasFollowing: Bool
    let paused: Bool
    let otherNames: [String]
    /// The names of desktops on a display that isn’t connected now.
    let awayNames: [String]
    var name: String
    var defaultMode: WorkspaceDefaultMode?
    var defaultFile: String?
    var keep: Bool
    var follow: Bool
    var signIn: SignIn

    init(desktop: SavedLayoutDesktop, entry: WorkspaceCatalog.Entry?, navigation: DesktopNavigation?,
         position: WorkspaceReservation?, originalPosition: WorkspaceReservation?,
         saved: Bool, following: Bool, paused: Bool, otherNames: [String], awayNames: [String] = [],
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
        self.awayNames = awayNames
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
    var nameProblem: String? {
        let problem = WorkspacePrompt.nameProblem(name, existingNames: otherNames)
        guard problem == nil, WorkspacePrompt.nameProblem(name, existingNames: awayNames) != nil else { return problem }
        return "A desktop on a display that isn’t connected has this name."
    }
    /// A desktop without a name of its own keeps its number.
    var canKeepNumber: Bool {
        entry?.usesDesktopNumber == true || navigation?.order.contains(desktop.spaceID) == true
    }
    var isHere: Bool { navigation.map { $0.current == desktop.spaceID } ?? true }
    private var savedSignIn: SignIn { originalPosition.map(SignIn.reconnect) ?? (entry?.remindAtSignIn == true ? .remind : .off) }
    var hasChanges: Bool {
        trimmedName != (entry?.customName ?? "") || defaultFile != entry?.defaultLayoutFile
            || defaultMode != entry?.defaultMode
            || follow != wasFollowing || keep != alreadySaved || (keep && signIn != savedSignIn)
    }

    /// The desktop as it is now, with what the user changed in an earlier look at it.
    func taking(changesOf draft: WorkspaceContinuitySettings) -> Self {
        if draft.trimmedName != (draft.entry?.customName ?? "") { name = draft.name }
        if draft.defaultMode != draft.entry?.defaultMode { defaultMode = draft.defaultMode }
        if draft.defaultFile != draft.entry?.defaultLayoutFile { defaultFile = draft.defaultFile }
        if draft.keep != draft.alreadySaved { keep = draft.keep }
        if draft.follow != draft.wasFollowing { follow = draft.follow }
        if draft.signIn != draft.savedSignIn { signIn = draft.signIn }
        return self
    }

    var desktopTitle: String {
        if let navigation, let index = navigation.order.firstIndex(of: desktop.spaceID) {
            return "Desktop \(index + 1)"
        }
        return "Current desktop"
    }
}

/// What the saved setup has for one desktop, for the page to say in words.
enum WorkspaceSavedContents: Equatable {
    struct App: Equatable {
        let name: String
        var windows = 1
    }

    case unreadable
    /// There is no saved setup.
    case nothingSaved
    /// There is a saved setup. None of its desktops is linked to this one.
    case notLinked
    /// The desktop was saved without windows.
    case empty(LayoutMode)
    /// `unnamed` counts the windows of apps that BetterTile cannot name. Their bundle IDs are not shown as names.
    case windows(LayoutMode, apps: [App], unnamed: Int)

    init(mode: LayoutMode, document: SavedLayoutDocument?, appName: (String) -> String?) {
        guard let document, !document.slots.isEmpty else { self = .empty(mode); return }
        var order: [String] = [], counts: [String: Int] = [:], unnamed = 0
        for slot in document.slots {
            guard let id = slot.bundleIdentifier else { unnamed += 1; continue }
            let key = id.lowercased()
            if counts[key] == nil { order.append(id) }
            counts[key, default: 0] += 1
        }
        let apps = order.compactMap { id -> App? in
            let windows = counts[id.lowercased(), default: 0]
            guard let name = appName(id), !name.isEmpty else { unnamed += windows; return nil }
            return App(name: name, windows: windows)
        }
        self = .windows(mode, apps: apps, unnamed: unnamed)
    }

    var summary: String {
        switch self {
        case .unreadable: "Unavailable"
        case .nothingSaved: "Nothing saved yet"
        case .notLinked: "Not saved yet"
        case let .empty(mode): "Saved empty · \(mode.title) mode"
        case let .windows(mode, apps, unnamed):
            "\(Self.counted(apps.reduce(unnamed) { $0 + $1.windows }, "window")) · \(mode.title) mode"
        }
    }

    /// The line under the summary. It names a few apps and counts the others.
    var detail: String { detail(naming: 4) }
    /// Every app by name, for the tooltip.
    var fullDetail: String { detail(naming: .max) }

    private func detail(naming limit: Int) -> String {
        switch self {
        case .unreadable: return "BetterTile couldn’t read the saved setup."
        case .nothingSaved: return "Choose Save Current Setup to remember these windows."
        case .notLinked: return "No desktop in the saved setup is linked to this one."
        case .empty: return "No windows were saved on this desktop."
        case let .windows(_, apps, unnamed):
            var parts = apps.prefix(limit).map { $0.windows == 1 ? $0.name : "\($0.name) (\($0.windows) windows)" }
            if apps.count > limit { parts.append(Self.counted(apps.count - limit, "more app")) }
            if unnamed > 0 {
                parts.append("\(Self.counted(unnamed, "window")) with no app name")
            }
            return parts.joined(separator: ", ")
        }
    }

    private static func counted(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }
}

/// Lives with the Settings window, like the Saved Layout editor. Back, Forward
/// and sidebar searches must not drop a name or attach it to a different Space.
@MainActor @Observable final class WorkspaceSettingsEditor {
    var draft: WorkspaceContinuitySettings?
    var pending: WorkspaceContinuitySettings?
    var error: String? { didSet { refused = nil } }
    /// The command that `error` refused before it started. Set after `error`.
    fileprivate(set) var refused: WorkspaceSetupStatus.Command?
    var saved = false
    /// The user finished a choice while a command or a visit ran. The page keeps it afterwards.
    var keepsLater = false

    var canSaveDefaults: Bool {
        guard let draft, pending == nil else { return false }
        return draft.hasChanges && (draft.canKeepNumber || !draft.trimmedName.isEmpty) && draft.nameProblem == nil
    }

    /// A name that is taken does not hold back the mode and the layout.
    var canSaveChoices: Bool {
        guard let draft, pending == nil, draft.nameProblem != nil else { return canSaveDefaults }
        return draft.defaultMode != draft.entry?.defaultMode || draft.defaultFile != draft.entry?.defaultLayoutFile
    }

    /// A choice that can be kept is kept first. A name that cannot be kept stays in its field, and the setup has the earlier one.
    var canRestoreSetup: Bool { pending == nil && !canSaveDefaults }
    var canSaveSetup: Bool { pending == nil }

    /// Acceptance starts a capture. Keep the draft until the runtime commits it,
    /// even if Settings shows a different page when the capture finishes.
    func saveSetup(revision: Int, save: (Int, WorkspaceContinuitySettings?) -> String?) {
        guard canSaveSetup else { return }
        let edits = canSaveDefaults ? draft : nil
        error = save(revision, edits)
        if error != nil { refused = .save }
    }

    func restoreSetup(revision: Int, restore: (Int) -> String?) {
        guard canRestoreSetup else { return }
        error = restore(revision)
        if error != nil { refused = .restore }
    }

    /// The user may have gone to another desktop, added one or saved the setup since the page read this one.
    /// What the user changed here still belongs to this desktop. A problem stays until the user has read it.
    func refreshDraft(load: () -> WorkspaceContinuitySettings?) {
        guard pending == nil else { return }
        guard let draft, draft.hasChanges else { show(load()); return }
        guard let current = load() else { return }
        guard current.desktop == draft.desktop else {
            // The display is here without the desktop. An other display can come back.
            guard current.desktop.displayID == draft.desktop.displayID, let order = current.navigation?.order,
                  !order.contains(draft.desktop.spaceID) else { return }
            show(current)
            if draft.nameProblem == nil { error = WorkspaceRuntime.lostEdits(draft) }
            return
        }
        let next = current.taking(changesOf: draft)
        if next.hasChanges { self.draft = next } else { show(next) }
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
        // A name that cannot be kept ends with the look at its desktop. The page said so.
        guard let current = draft, current.hasChanges, current.nameProblem == nil else { replace(with: next); return }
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
        show(next)
        error = nil
    }

    private func show(_ next: WorkspaceContinuitySettings?) {
        draft = next
        keepsLater = false
        pending = nil
        saved = false
    }

    func save(in runtime: WorkspaceRuntime) {
        guard canSaveChoices, let shown = draft else { return }
        let now = runtime.continuitySettings(on: shown.desktop.displayID, selecting: shown.desktop.spaceID)
        let draft = now?.taking(changesOf: shown) ?? shown
        let isNamed = shown.nameProblem == nil
        if let problem = runtime.saveContinuity(draft, name: isNamed ? draft.trimmedName : draft.entry?.customName ?? "", defaultFile: draft.defaultFile) {
            error = problem
            return
        }
        replace(with: runtime.continuitySettings(on: draft.desktop.displayID, selecting: draft.desktop.spaceID))
        // The text that cannot be a name stays in its field.
        if !isNamed { self.draft?.name = shown.name }
        saved = true
    }

    /// The user finished a choice and closed the page while a command or a visit runs. The choice is kept when that ends.
    func keepWithoutPage(in runtime: WorkspaceRuntime) {
        guard keepsLater else { return }
        Task { [weak runtime] in
            // A page that opens meanwhile keeps the choice itself.
            while keepsLater, let runtime, runtime.model.hasAccessibilityPermission {
                if runtime.canReadDesktops {
                    keepsLater = false
                    save(in: runtime)
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}

/// The desktops of one display, for the pictures at the top of the page.
struct WorkspaceDisplayMap: Identifiable {
    let id: DisplayID
    let name: String
    let navigation: DesktopNavigation?
    let desktops: [DesktopBarItem]
    /// The app of each window, for the icons.
    let apps: [WindowID: String]
}

/// The page has two parts. The setup is every desktop together: its pictures, Save and Restore. Under it are
/// the choices of the one desktop that is selected in the pictures. A choice is kept at once.
struct WorkspaceSettingsPage: View {
    let runtime: WorkspaceRuntime
    let editor: WorkspaceSettingsEditor
    @State private var displays: [WorkspaceDisplayMap] = []
    @State private var display: DisplayID?
    /// A command, a visit or a drag kept the page from reading the desktops.
    @State private var awaitsDesktops = false
    /// The picture that the user clicked meanwhile.
    @State private var clicked: (NativeSpaceID, DisplayID)?
    @State private var forgetRevision: Int?
    @State private var login = SystemLaunchAtLogin.shared.state
    /// The result that was there when the page opened. It can be old, so the page says that it is.
    @State private var earlierResult: String?
    @FocusState private var naming: Bool

    init(runtime: WorkspaceRuntime, editor: WorkspaceSettingsEditor) {
        self.runtime = runtime
        self.editor = editor
        _earlierResult = State(initialValue: runtime.setup.outcome)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsSpacing.s5) {
                setupGroup
                notices
                if runtime.model.hasAccessibilityPermission {
                    selectedDesktop.disabled(runtime.setup.busy)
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
        // While a command, a visit or a change of the desktop runs, the page keeps what it shows.
        .onChange(of: runtime.canReadDesktops ? runtime.setup.revision : nil, initial: true) { refresh() }
        // A new command makes an earlier problem old, and its result is news again.
        .onChange(of: runtime.setup.busy) { _, busy in if busy { (editor.error, earlierResult) = (nil, nil) } }
        // The end of a visit or a drag sends no notice.
        .task(id: awaitsDesktops) {
            while awaitsDesktops, !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                refresh()
            }
        }
        .onChange(of: naming) { _, focused in
            if !focused { keepName() }
        }
        .onDisappear {
            keepName()
            editor.keepWithoutPage(in: runtime)
            // The result has no time. Days later it would look like news.
            if !runtime.setup.busy, runtime.setup.problem == nil { runtime.setup.outcome = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in keepName() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login = SystemLaunchAtLogin.shared.state
            refresh()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)) { _ in
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            refresh()
        }
    }

    // MARK: Every desktop together

    private var setupGroup: some View {
        let setup = runtime.setup
        return SettingsGroup(searchTitle: "Setup") {
            VStack(alignment: .leading, spacing: 0) {
                setupHeader
                if failedCommand != nil {
                    problemNotice
                        .padding(.horizontal, SettingsSpacing.s3)
                        .padding(.bottom, SettingsSpacing.s3)
                }
                if runtime.model.hasAccessibilityPermission { desktopPictures.disabled(setup.busy) }
            }
            SettingsRow("Ask to Restore on Launch", caption: launchDetail) {
                // Swift 6.3.3 crashes when the bound method is passed directly to Binding.
                Toggle("Ask to Restore on Launch", isOn: Binding(
                    get: { setup.restoreOnLaunch },
                    set: { runtime.setRestoreOnLaunch($0) }
                ))
                    .labelsHidden().toggleStyle(.switch)
                    .disabled(setup.busy || (!setup.restoreOnLaunch && (setup.unreadable || !setup.hasExplicitSave)))
            }
        } footer: {
            SettingsPageLink("For an arrangement that you can reuse on any desktop, use [Saved Layouts](page).") {
                runtime.model.requestedSettingsDestination = .savedLayouts
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SettingsMetrics.rowInset)
        }
    }

    @ViewBuilder private var setupHeader: some View {
        let setup = runtime.setup
        let revision = setup.revision
        // Progress and results take the place of the hint. They keep its height, so nothing below moves.
        let idleHint = setup.summary == nil ? Self.saveDetail : Self.restoreDetail
        if setup.busy {
            // As many lines as before, so nothing below moves.
            headerText("Your setup", setup.progress ?? " ", setup.summary == nil ? nil : runtime.progressDetail,
                       setup.summary == nil ? nil : " ", reserving: idleHint) {
                ZStack(alignment: .trailing) {
                    // As wide as the buttons that it replaces, so the lines beside it wrap as before.
                    setupButtons(revision: revision).hidden()
                    HStack(spacing: SettingsSpacing.s3) {
                        ProgressView().controlSize(.small)
                        // It takes the place of the button that started the command, so the second click of a double click lands here.
                        Button("Cancel") { if !NSApp.isRepeatedClick { runtime.cancelSetup() } }.buttonBorderShape(.capsule).settingsFrameProbe("cancel-setup")
                    }
                }
            }
        } else if setup.unreadable {
            headerText("Your setup", "BetterTile couldn’t read the saved setup. The file is unchanged, and Save Current Setup can’t replace it.",
                       "Fix the file, or move it to another folder to keep it. Then choose Reload. Without the file, you can save a new setup.") { EmptyView() }
            HStack(spacing: SettingsSpacing.s2) {
                Button("Show in Finder") { runtime.revealSetupFile() }
                Button("Reload") { reload() }.disabled(editor.pending != nil).settingsFrameProbe("reload-setup")
            }
            .buttonBorderShape(.capsule)
            .padding(.horizontal, SettingsMetrics.rowInset)
            .padding(.bottom, SettingsMetrics.rowVerticalPadding)
            .settingsFrameProbe("unreadable-setup")
        } else {
            let title = setup.summary == nil ? "Save your desktops" : "Your setup"
            // The result of a restore takes the place of its hint. A problem has its own notice.
            let result = setup.problem == nil && editor.error == nil ? setup.outcome : nil
            let update = setup.summary == nil ? nil : Self.updateDetail
            let hint = result != nil ? nil : idleHint
            ViewThatFits(in: .horizontal) {
                headerText(title, setup.savedSummary, update, hint, result: result, reserving: idleHint) { setupButtons(revision: revision) }
                    .frame(idealWidth: 580)
                VStack(alignment: .leading, spacing: 0) {
                    headerText(title, setup.savedSummary, update, hint, result: result, reserving: idleHint) { EmptyView() }
                    setupButtons(revision: revision)
                        .padding(.horizontal, SettingsMetrics.rowInset)
                        .padding(.bottom, SettingsMetrics.rowVerticalPadding)
                }
            }
            // Keep the summary beside the controls. A list of desktops needs the whole width.
            if result != nil { resultNotes(setup.outcomeLines) }
        }
    }

    /// The header or the problem banner shows the first line.
    @ViewBuilder private func resultNotes(_ lines: [String]) -> some View {
        if lines.count > 1 {
            VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
                ForEach(Array(lines.enumerated().dropFirst()), id: \.offset) { index, note in
                    HStack(alignment: .firstTextBaseline, spacing: SettingsSpacing.s2) {
                        if lines.count > 2 {
                            Text("•").foregroundStyle(SettingsColor.text2).accessibilityHidden(true)
                        }
                        Text(note).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .settingsFrameProbe("setup-note-\(index)")
                }
            }
            .font(SettingsFont.caption).foregroundStyle(SettingsColor.text1)
            .padding(.horizontal, SettingsMetrics.rowInset)
            .padding(.bottom, SettingsSpacing.s3)
        }
    }

    /// - Parameter reserving: The last line, or the result, is at least as tall as this text.
    private func headerText(_ title: String, _ lines: String?..., result: String? = nil, reserving: String? = nil,
                            @ViewBuilder control: () -> some View) -> some View {
        var above = lines.compactMap { $0 }
        let last = result == nil ? above.popLast() : nil
        func caption(_ text: String) -> some View {
            Text(text).font(SettingsFont.caption).foregroundStyle(SettingsColor.text2).fixedSize(horizontal: false, vertical: true)
        }
        return HStack(alignment: .center, spacing: SettingsSpacing.s4) {
            VStack(alignment: .leading, spacing: 2) {
                SettingsSearchTitle(title, title: "Your setup").font(SettingsFont.itemTitle).foregroundStyle(SettingsColor.text1)
                ForEach(Array(above.enumerated()), id: \.offset) { _, line in caption(line) }
                ZStack(alignment: .topLeading) {
                    if let reserving { caption(reserving).hidden() }
                    if let last { caption(last) }
                    if let result {
                        let isEarlier = result == earlierResult
                        let summary = runtime.setup.outcomeLines.first ?? result
                        Text(isEarlier ? "Last result: \(summary)" : summary).font(SettingsFont.caption).foregroundStyle(SettingsColor.text1)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            .settingsRowTestHook(isEarlier ? "earlier outcome" : "outcome")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
        .padding(.horizontal, SettingsMetrics.rowInset)
        .padding(.top, SettingsSpacing.s4).padding(.bottom, SettingsSpacing.s3)
        .settingsSearchRow("Your setup")
        .settingsRowTestHook("Your setup")
    }

    static let saveDetail = "Save the apps, window positions and modes on all your desktops. Restore Setup puts windows back on their desktops, even after a restart."
    static let updateDetail = "Saving again replaces this setup."
    static let restoreDetail = "Restore Setup reopens apps and puts windows back on their saved desktops."
    static let chooseDetail = "Select a desktop to edit its settings below without switching to it."
    static let nameNote = "Names and choices last until you quit. Save Current Setup keeps them on this Mac."

    private func setupButtons(revision: Int) -> some View {
        let hasSetup = runtime.setup.summary != nil
        let save = Button("Save Current Setup") {
            guard !NSApp.isRepeatedClick else { return }
            editor.saveSetup(revision: revision, save: runtime.saveCurrentSetup)
        }
        .disabled(!runtime.hasWorkspaceStore || !editor.canSaveSetup)
        .help("Save every desktop of every connected display. It replaces the last save. Minimized windows and hidden apps are left out.")
        let restore = Button("Restore Setup") { if !NSApp.isRepeatedClick { self.restore(revision) } }
            .disabled(!hasSetup || !editor.canSaveSetup)
            .help("Put back every saved desktop. Other windows stay where they are. Each app decides which documents it opens.")
        return HStack(spacing: SettingsSpacing.s2) {
            if hasSetup {
                save
                restore.buttonStyle(.borderedProminent)
            } else {
                save.buttonStyle(.borderedProminent)
            }
        }
        .buttonBorderShape(.capsule)
        .fixedSize()
        .disabled(!runtime.model.hasAccessibilityPermission || runtime.setup.busy)
        .settingsFrameProbe("setup-buttons")
    }

    /// A name that is still being typed is kept first. The command then belongs to the revision that this made.
    private func restore(_ shown: Int) {
        var expected = shown
        if editor.canSaveDefaults, shown == runtime.setup.revision {
            keep()
            guard editor.canRestoreSetup else {
                // The page keeps the choice when a visit or a drag ends, and says nothing about it.
                if editor.keepsLater { (editor.error, editor.refused) = (WorkspaceRuntime.busy, .restore) }
                return
            }
            expected = runtime.setup.revision
        }
        editor.restoreSetup(revision: expected) { runtime.restoreSetup(revision: $0) }
    }

    private var desktopPictures: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s3) {
            // The page can open while a command runs.
            if displays.isEmpty, runtime.setup.busy {
                Text("Your desktops show here when this is done.").font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                    .settingsRowTestHook("no pictures yet")
            }
            ForEach(displays) { map in
                VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
                    if displays.count > 1 {
                        Label(map.name, systemImage: "display").font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                    }
                    if map.desktops.isEmpty {
                        Text("No regular desktop shows here now.").font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                    } else {
                        WorkspaceDesktopMap(runtime: runtime, map: map, draft: editor.draft) { select($0, in: map) }
                    }
                }
            }
            if displays.reduce(0, { $0 + $1.desktops.count }) > 1 {
                Text(Self.chooseDetail).font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, SettingsMetrics.rowInset - SettingsSpacing.s3)
            }
        }
        .padding(.horizontal, SettingsSpacing.s3).padding(.bottom, SettingsSpacing.s3)
        .settingsSearchRow("Choose a desktop")
        .settingsRowTestHook("Choose a desktop")
        .settingsFrameProbe("desktop-pictures")
    }

    private var launchDetail: String {
        let setup = runtime.setup
        guard setup.hasExplicitSave || setup.unreadable else { return "After your first save, BetterTile can ask when it opens." }
        guard setup.restoreOnLaunch else { return "Your windows stay where they are when BetterTile opens." }
        let detail = "When BetterTile opens, it asks if you want your setup back."
        switch login {
        case .off: return detail + " To open it at sign-in, turn on Launch at login in General."
        case .needsApproval: return detail + " To open it at sign-in, allow BetterTile in Login Items."
        case .on, .unavailable: return detail
        }
    }

    // MARK: Results

    /// Keep Save and Restore problems above the desktop pictures, which can fill
    /// the window. A problem with a desktop's settings belongs by its editor.
    private var failedCommand: WorkspaceSetupStatus.Command? {
        editor.error == nil ? runtime.setup.failed : editor.refused
    }

    @ViewBuilder private var problemNotice: some View {
        // The header already explains a file that BetterTile couldn't read.
        if let error = editor.error ?? runtime.setup.problem, editor.error != nil || failedCommand != nil || !runtime.setup.unreadable {
            let failed = failedCommand
            let next = nextStep(after: failed), dismiss = NoticeBanner.Action(title: "Dismiss") { dismissProblem() }
            let lines = editor.error == nil ? runtime.setup.problemLines : []
            let notice = Self.notice(lines.first ?? error, after: failed)
            NoticeBanner(notice.kind, title: notice.title, message: notice.message,
                         action: next ?? dismiss, secondaryAction: failed == nil || next == nil ? nil : dismiss)
                .disabled(runtime.setup.busy)
                .settingsFrameProbe("workspace-problem")
            resultNotes(lines)
        }
        // The header shows a result. Next to a problem, what else happened stays here. The banner above shows its own text.
        if editor.error ?? runtime.setup.problem != nil, let outcome = runtime.setup.pageOutcome, outcome != editor.error {
            StatusMessage(model: runtime.model, text: outcome).settingsRowTestHook("outcome")
        }
    }

    @ViewBuilder private var notices: some View {
        if let pending = editor.pending {
            NoticeBanner(.warning, title: "You have unsaved changes",
                message: "Discard them to open \(pending.desktopTitle)?",
                action: .init(title: "Discard and Open") {
                    editor.replace(with: pending)
                    display = pending.desktop.displayID
                }, secondaryAction: .init(title: "Keep Editing") { editor.pending = nil })
                .disabled(runtime.setup.busy)
        }
        if failedCommand == nil { problemNotice }
        // The group above says when the setup was saved, and how much.
        if let message = runtime.model.statusMessage, message != editor.error ?? runtime.setup.problem,
           message != runtime.setup.outcome, message != runtime.setup.savedMessage, message != BetterTileModel.accessibilityGranted {
            StatusMessage(model: runtime.model).settingsRowTestHook("status")
        }
    }

    /// What the page shows for a problem. A command that the user stopped did not fail.
    static func notice(_ problem: String, after failed: WorkspaceSetupStatus.Command?) -> (kind: NoticeBanner.Kind, title: String, message: String?) {
        guard problem != WorkspaceRuntime.busy else { return (.warning, "BetterTile is still busy", "Try again in a moment.") }
        guard let failed, problem.hasPrefix(WorkspaceSetupStatus.cancelled(failed)) else { return (.problem, problemTitle(failed), problem) }
        let stopped = WorkspaceSetupStatus.cancelled(failed), detail = problem.dropFirst(stopped.count).trimmingCharacters(in: .whitespaces)
        return (.warning, String(stopped.dropLast()), detail.isEmpty ? nil : detail)
    }

    static func problemTitle(_ failed: WorkspaceSetupStatus.Command?) -> String {
        switch failed {
        case .save: "Couldn’t finish saving your setup"
        case .restore: "Couldn’t finish restoring your setup"
        case nil: "Check your workspaces"
        }
    }

    /// What the user can do about a problem here. Nil when there is nothing.
    private func nextStep(after failed: WorkspaceSetupStatus.Command?) -> NoticeBanner.Action? {
        if editor.pending == nil, failed == nil || !runtime.setupFileIsCurrent {
            return .init(title: "Reload") { reload() }
        }
        // Restore waits while a default has unsaved changes. Save needs a valid name.
        guard let failed, failed == .restore ? editor.canRestoreSetup : editor.canSaveSetup else { return nil }
        return .init(title: "Try Again") { retry(failed) }
    }

    private func reload() {
        guard editor.pending == nil else { return }
        editor.error = runtime.reloadSetupIfChanged()
        // Reconcile the saved data with the draft exactly as when the
        // page reopens. Only an explicit Revert should discard edits.
        if editor.error == nil { refresh() }
    }

    /// The status row and the result would repeat the text that the user dismissed.
    private func dismissProblem() {
        let setup = runtime.setup
        if let status = runtime.model.statusMessage, status == setup.problem || status == setup.outcome { runtime.model.statusMessage = nil }
        setup.dismissProblem()
        editor.error = nil
    }

    private func retry(_ command: WorkspaceSetupStatus.Command) {
        let revision = runtime.setup.revision
        switch command {
        case .save: editor.saveSetup(revision: revision, save: runtime.saveCurrentSetup)
        case .restore: editor.restoreSetup(revision: revision) { runtime.restoreSetup(revision: $0) }
        }
    }

    private var forgetSetup: some View {
        let revision = runtime.setup.revision
        return SettingsGroup(searchTitle: "Storage") {
            SettingsRow("Saved data", caption: "Forget Setup removes the saved setup, names and choices from this Mac. Your windows stay open.") {
                Button("Forget Setup…", role: .destructive) {
                    runtime.cancelLaunchOffer()
                    forgetRevision = revision
                }
                    .buttonBorderShape(.capsule)
                    .disabled(runtime.setup.busy || !editor.canRestoreSetup)
                    .confirmationDialog("Forget this setup?", isPresented: Binding(
                        get: { forgetRevision != nil }, set: { if !$0 { forgetRevision = nil } }
                    ), presenting: forgetRevision) { expected in
                        Button("Forget Setup", role: .destructive) {
                            guard editor.canRestoreSetup, !runtime.setup.busy, expected == runtime.setup.revision else {
                                editor.error = "The setup changed meanwhile, so nothing was removed."
                                return
                            }
                            if runtime.setPersistence(false) { reloadSelection() }
                            else { editor.error = "Couldn’t forget this setup. The existing file was kept." }
                        }
                    } message: { _ in
                        Text("This removes all desktop names, window modes, layout links and saved window positions. Your windows and Saved Layouts stay in place.")
                    }
            }
        }
    }

    // MARK: One desktop

    @ViewBuilder private var selectedDesktop: some View {
        if let draft = editor.draft {
            SettingsGroup(searchTitle: "Desktop") {
                HStack(spacing: SettingsSpacing.s2) {
                    Text(desktopHeader(draft)).font(SettingsFont.headline).foregroundStyle(SettingsColor.text1)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: SettingsSpacing.s3)
                    if !draft.isHere {
                        Button("Go to \(draft.desktopTitle)") {
                            keep()
                            refresh()
                            if let draft = editor.draft { runtime.goToDesktop(draft) }
                        }
                        .controlSize(.small).buttonBorderShape(.capsule)
                        .disabled(draft.hasChanges && !editor.canSaveDefaults || editor.pending != nil)
                    }
                }
                // The height of the button, so the rows stay when another desktop is chosen.
                .frame(minHeight: 20)
            } content: {
                savedContentsRow(draft.savedContents(in: runtime))
                if draft.isHere, draft.entry == nil, !runtime.unpairedWorkspaces.isEmpty {
                    SettingsRow("Saved workspace", caption: "Connect its name and defaults to this desktop. Your windows stay where they are.") {
                        Menu("Connect Workspace…") {
                            ForEach(runtime.unpairedWorkspaces, id: \.id) { entry in
                                Button(entry.name) {
                                    refresh()
                                    if let draft = editor.draft, runtime.reconnect(entry, to: draft) { reloadSelection() }
                                    else { editor.error = "The desktop changed. Choose Reload to continue." }
                                }
                            }
                        }
                        .fixedSize().disabled(draft.hasChanges || editor.pending != nil)
                    }
                }
                identityRows(draft)
            } footer: {
                if draft.linkIsTemporary && !draft.hasChanges {
                    GroupFooter(help: WorkspaceRuntime.linkNote).settingsRowTestHook("temporary link")
                } else if !draft.alreadySaved, draft.entry != nil {
                    GroupFooter(help: Self.nameNote)
                }
            }

            // A choice that could not be kept, or one that Saved Layouts proposes.
            if draft.hasChanges, !naming {
                HStack {
                    // The row above says what is wrong with the name.
                    Text(draft.nameProblem == nil ? "This choice is not kept yet." : "The earlier name stays until you type another one.")
                        .font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Revert") { reloadSelection() }.disabled(editor.pending != nil)
                    Button("Keep") { keep() }.disabled(!editor.canSaveDefaults)
                }
                .buttonBorderShape(.capsule)
                .padding(.horizontal, SettingsMetrics.groupEdgeInset)
                .settingsRowTestHook("unsaved")
            }
        } else if runtime.canReadDesktops {
            SettingsGroup(searchTitle: "Desktop") {
                SettingsRow("No regular desktop shows now", searchTitle: "Desktop name", caption: "A name and defaults belong to a regular desktop. Save and Restore still work.") {
                    Button("Try Again") { refresh() }.buttonBorderShape(.capsule)
                }
            }
        }
    }

    /// Information, not a setting. It keeps one height for every desktop, so the rows under it do not move.
    private func savedContentsRow(_ contents: WorkspaceSavedContents) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("In your saved setup").font(SettingsFont.body).foregroundStyle(SettingsColor.text1)
            Group {
                Text(contents.summary).lineLimit(1)
                Text(contents.detail).lineLimit(2, reservesSpace: true)
            }
            .font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .padding(.horizontal, SettingsMetrics.rowInset)
        .help(contents.fullDetail)
        .settingsRowTestHook("In your saved setup")
        .settingsFrameProbe("saved-contents")
    }

    /// Each display has its own Desktop 1.
    private func desktopHeader(_ draft: WorkspaceContinuitySettings) -> String {
        guard displays.count > 1, let map = displays.first(where: { $0.id == draft.desktop.displayID }) else { return draft.desktopTitle }
        return "\(draft.desktopTitle) · \(map.name)"
    }

    @ViewBuilder private func identityRows(_ draft: WorkspaceContinuitySettings) -> some View {
        @Bindable var settings = draft
        let layouts = runtime.model.savedLayoutActions.entries
        // The library is not read while Saved Layouts is off, so the row keeps the link and offers no choice.
        let layoutsAreOff = !runtime.model.savedLayoutsEnabled
        let appMode = runtime.model.configuration.defaultLayoutMode.availableMode
        let canAct = draft.isHere && draft.entry != nil && !draft.hasChanges && editor.pending == nil
        let mode = (draft.entry?.defaultMode?.mode ?? runtime.model.configuration.defaultLayoutMode).availableMode
        let current = draft.isHere ? runtime.model.activeMode(for: draft.desktop.displayID) : nil

        SettingsRow("Desktop name", caption: draft.nameProblem ?? "Shows in the Desktop Bar, the menus and here.") {
            TextField("Desktop name", text: $settings.name, prompt: Text(draft.desktopTitle).foregroundStyle(SettingsColor.text3))
                .labelsHidden().textFieldStyle(.plain).savedLayoutWell().frame(width: 224)
                .focused($naming)
                .onSubmit { keep() }
                // A field that is being edited keeps its text. Another desktop gets its own field.
                .id(draft.desktop)
        }
        SettingsRow("Default window mode", caption: "How the first windows on this desktop open."
                        + (current.map { $0 == mode ? "" : " Now it uses \($0.title)." } ?? "")) {
            HStack(spacing: SettingsSpacing.s2) {
                if canAct, let current, current != mode {
                    Button("Use \(mode.title) Now") { act(.useMode) }
                        .buttonBorderShape(.capsule).settingsRowTestHook("Use Now")
                }
                Picker("Default window mode", selection: kept(\.defaultMode, of: draft)) {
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
                .labelsHidden().fixedSize()
            }
        }
        SettingsRow("Saved Layout", caption: layoutDetail(draft, layouts: layouts, areOff: layoutsAreOff)) {
            VStack(alignment: .trailing, spacing: SettingsSpacing.s2) {
                Picker("Saved Layout", selection: kept(\.defaultFile, of: draft)) {
                    Text("None").tag(String?.none)
                    if let file = draft.defaultFile, !layouts.contains(where: { $0.file == file }) {
                        Text(layoutsAreOff ? "Linked layout" : "Unavailable layout").tag(Optional(file))
                    }
                    ForEach(layouts) { layout in
                        Text(layout.name).tag(Optional(layout.file))
                    }
                }
                .labelsHidden().frame(width: 224, alignment: .trailing)
                .disabled(layoutsAreOff)
                if canAct, !layoutsAreOff, let file = draft.entry?.defaultLayoutFile, layouts.contains(where: { $0.file == file }) {
                    HStack(spacing: SettingsSpacing.s2) {
                        Button("Preview…") { act(.previewLayout) }
                            .help("See which windows will move and which apps may open.")
                            .accessibilityLabel("Preview linked Saved Layout")
                            .settingsRowTestHook("Preview Layout").settingsFrameProbe("preview-layout")
                        Button("Apply Layout") { act(.applyLayout) }
                            .settingsRowTestHook("Apply Layout").settingsFrameProbe("apply-layout")
                    }
                    .buttonBorderShape(.capsule)
                }
            }
        }
    }

    private func layoutDetail(_ draft: WorkspaceContinuitySettings, layouts: [SavedLayoutActionEntry], areOff: Bool) -> String {
        if areOff { return "Saved Layouts is off." + (draft.defaultFile == nil ? "" : " This desktop keeps its layout.") }
        guard let file = draft.defaultFile else { return "A layout that you can apply on this desktop with one click." }
        guard let layout = layouts.first(where: { $0.file == file }) else { return "This layout is unavailable. Choose another or select None." }
        guard draft.isHere else { return "Go to \(draft.desktopTitle) to apply this layout there. The saved setup stays unchanged." }
        return "Uses \(layout.document.mode.title) mode. Preview shows which windows may move and which apps may open. Your saved setup stays unchanged."
    }

    // MARK: Keeping a choice

    /// A picker keeps its choice at once, as in System Settings. The page can read the desktop again while the menu is open.
    private func kept<Value: Equatable>(_ choice: ReferenceWritableKeyPath<WorkspaceContinuitySettings, Value>,
                                        of shown: WorkspaceContinuitySettings) -> Binding<Value> {
        Binding(get: { shown[keyPath: choice] }, set: {
            guard let draft = editor.draft, draft.desktop == shown.desktop, $0 != draft[keyPath: choice] else { return }
            draft[keyPath: choice] = $0
            keep()
        })
    }

    private func act(_ action: WorkspaceRuntime.WorkspaceAction) {
        // The first click of a double click already began it.
        guard !NSApp.isRepeatedClick, runtime.model.savedLayoutApplier?.mustWait != true else { return }
        refresh()
        if let draft = editor.draft { editor.error = runtime.perform(action, for: draft) }
    }

    /// Return, another field, another desktop, another page or another app ends the typing.
    private func keepName() {
        guard let draft = editor.draft, draft.trimmedName != (draft.entry?.customName ?? "") else { return }
        keep()
    }

    private func keep() {
        guard editor.canSaveChoices else { return }
        guard runtime.canReadDesktops else { editor.keepsLater = true; awaitsDesktops = true; return }
        editor.save(in: runtime)
        if editor.error == nil {
            // The page shows the choice itself.
            runtime.model.statusMessage = nil
            refresh()
        }
    }

    private func select(_ id: NativeSpaceID, in map: WorkspaceDisplayMap) {
        if let draft = editor.draft, draft.desktop.spaceID == id, draft.desktop.displayID == map.id { return }
        // The desktops settle for a moment after each switch.
        guard runtime.canReadDesktops else {
            if !runtime.setup.busy { (clicked, awaitsDesktops) = ((id, map.id), true) }
            return
        }
        clicked = nil
        keepName()
        // The user chose this desktop, wherever it is in the order now. A removed one leaves the pictures.
        if let next = runtime.continuitySettings(on: map.id, selecting: id) { editor.open(next) }
        refresh()
    }

    private func reloadSelection() {
        load(editor.draft?.desktop.displayID ?? display, selecting: editor.draft?.desktop.spaceID)
        refresh()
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
        guard runtime.canReadDesktops else {
            awaitsDesktops = runtime.model.hasAccessibilityPermission && runtime.model.isSessionActive
            return
        }
        awaitsDesktops = false
        let apps = runtime.model.windowApps()
        displays = WorkspaceSettingsEditor.displayChoices(in: runtime).map { id, name in
            let live = runtime.continuitySettings(on: id)
            return WorkspaceDisplayMap(id: id, name: name, navigation: live?.navigation, desktops: live?.desktops ?? [], apps: apps)
        }
        let current = editor.draft?.desktop.displayID ?? display
        let connected = displays.contains { $0.id == current }
        editor.refreshDraft {
            selection(connected ? current : nil, selecting: connected ? editor.draft?.desktop.spaceID : nil)
        }
        display = editor.draft?.desktop.displayID ?? (connected ? current : nil)
        if editor.keepsLater {
            editor.keepsLater = false
            keep()
        }
        if let (space, display) = clicked {
            clicked = nil
            if let map = displays.first(where: { $0.id == display }) { select(space, in: map) }
        }
    }
}

/// The desktops of one display as small screens, in their macOS order. A saved desktop shows its saved windows.
private struct WorkspaceDesktopMap: View {
    let runtime: WorkspaceRuntime
    let map: WorkspaceDisplayMap
    let draft: WorkspaceContinuitySettings?
    let select: (NativeSpaceID) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 230), spacing: SettingsSpacing.s2, alignment: .top)],
                  alignment: .leading, spacing: SettingsSpacing.s2) {
            ForEach(map.desktops) { item in
                let saved = runtime.savedDesktop(item.desktop)
                let selected = item.desktop == draft?.desktop
                // The picture follows the name while the user types it, unless that name cannot be kept.
                let typed = selected && draft?.nameProblem == nil ? draft?.trimmedName : nil
                let name = typed ?? item.ownName ?? ""
                let detail = saved.map { Self.summary($0.document?.slots.count ?? 0) }
                    ?? (runtime.setup.hasExplicitSave ? "Not saved yet" : item.mode?.availableMode.title ?? "Regular desktop")
                PictureChoice(name.isEmpty ? "Desktop \(item.number)" : name,
                              detail: name.isEmpty ? detail : "Desktop \(item.number) · \(detail)",
                              badge: item.current ? "Here" : nil, isSelected: selected, action: { select(item.id) }) {
                    if let saved {
                        LayoutPicture(document: saved.document)
                    } else {
                        LayoutPicture(desktop: item, apps: map.apps)
                    }
                }
                .help(saved.map { "\(item.label) · Saved in \($0.mode.title) mode · \(detail)" } ?? item.label)
                .settingsFrameProbe("desktop-\(item.number)")
            }
        }
    }

    private static func summary(_ count: Int) -> String {
        switch count {
        case 0: "Empty"
        case 1: "1 window"
        default: "\(count) windows"
        }
    }
}

extension DesktopBarItem {
    /// The name that the user gave, without the generated ones.
    var ownName: String? {
        let numbered = "Desktop \(number)"
        guard let name, name != numbered, !name.hasPrefix(numbered + " · Display ") else { return nil }
        return name
    }
}
