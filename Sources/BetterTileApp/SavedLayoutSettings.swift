// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI
import UniformTypeIdentifiers

struct SavedLayoutSettings: View {
    @Bindable var editor: SavedLayoutEditor
    /// Nil only in previews and tests that edit layouts without a running model.
    var model: BetterTileModel? = nil
    /// Nil in tests that do not bind displays. The display set card is then hidden.
    var displayTriggers: DisplayTriggerStore? = nil
    /// Where the palette finds apps. Tests pass fixed lists.
    var paletteSource = SavedLayoutPaletteSource()
    var canvasInteraction = CanvasInteractionSource()
    var suppliedSession: SavedLayoutApplySession? = nil
    var targetOverride: SavedLayoutDesktop? = nil
    var targetNameOverride: String? = nil
    @State var groupsIntegration = SavedLayoutAppGroupsIntegration()
    @State private var search = ""
    @State var editing = false
    @State private var fallbackTarget = SavedLayoutTarget()
    @State var pagePlan = SavedLayoutPagePlan()
    var target: SavedLayoutTarget { model?.savedLayoutTarget ?? fallbackTarget }
    var readTargetDisplays: @MainActor () -> [LiveDisplay] = { DisplayFingerprintReader.current() }
    @AppStorage("savedLayoutsBindingsExpanded") private var bindingsExpanded = false
    /// True while the search needs the display bindings open. It never changes the stored choice.
    @State private var searchShowsBindings = false
    @State private var showsFileDetails = false
    @Environment(\.settingsSearch) private var settingsSearch
    @State private var nameAction: NameAction?
    @State private var proposedName = ""
    var suppliedCreation: SavedLayoutCreation? = nil
    private var creation: SavedLayoutCreation { suppliedCreation ?? editor.creation }
    @State private var floatPicker = false
    @State var deleteConfirmation = false
    private var updateAction: SavedLayoutEditorAction? {
        get { creation.updateToConfirm }
        nonmutating set { creation.updateToConfirm = newValue }
    }
    @State private var preferenceRequest: SavedLayoutPreferenceRequest?
    @State private var showingExport = false
    private var appGroups: AppGroupsDocument { model?.appGroupsStore.document ?? .init() }
    private var preferenceAppIDs: [String] {
        editor.document?.slots.flatMap { $0.prefer.compactMap { preference -> String? in if case let .app(id) = preference { id } else { nil } } } ?? []
    }
    @State var removeBindingOnDelete = false
    @State private var showKeyboard = false
    @State private var shapeMenuAnchor = AnchoredMenu()
    @FocusState private var nameFocused: Bool
    @State private var applications: [String: ApplicationChoice] = [:]
    /// The palette's running and installed apps, read while editing. Names fall back to them, as on the canvas,
    /// so an app the canvas names never reads "An app that is not installed" in the side card.
    @State var paletteApplications: [String: ApplicationChoice] = [:]
    @State private var applicationsResolved = false
    /// Apply state for this page. Created once the model's applier exists.
    @State private var ownedSession: SavedLayoutApplySession?
    private var session: SavedLayoutApplySession? { suppliedSession ?? ownedSession }

    private enum NameAction: String, Identifiable {
        case rename = "Rename", saveAs = "Save As"
        var id: Self { self }
    }

    var body: some View {
        @Bindable var creation = self.creation
        observedPage
        .sheet(item: $nameAction) { action in nameSheet(action) }
        .sheet(isPresented: $creation.showingSetup, onDismiss: {
            if let action = creation.setupDismissed(editor: editor, isApplying: isApplying) { perform(action) }
        }) {
            SavedLayoutNewLayoutSheet(onCancel: creation.cancelSetup, onContinue: creation.continueSetup)
        }
        .settingsPickerPanel(isPresented: $floatPicker, size: NSSize(width: 430, height: 480),
                             appearance: model?.configuration.overlayAppearance ?? OverlayAppearance()) { dismiss in
            SavedLayoutApplicationSheet(title: "Add Floating Window") { application in
                editor.assign(bundleID: application.bundleIdentifier, pane: nil, floating: true)
                dismiss()
            } onCancel: { dismiss() }
        }
        .alert(creation.confirmationTitle(editor: editor),
               isPresented: Binding(get: { creation.pending != nil }, set: { if !$0 { creation.keepEditing() } }),
               presenting: creation.pending) { action in
            if action.changesGeometry {
                Button("Cancel", role: .cancel) { creation.keepEditing() }
                Button("Continue") { creation.keepEditing(); perform(action) }
            } else {
                Button("Keep Editing", role: .cancel) { creation.keepEditing() }
                Button("Discard Draft", role: .destructive) { creation.keepEditing(); perform(action) }
            }
        } message: { action in
            Text(confirmationText(for: action))
        }
        .sheet(isPresented: $deleteConfirmation) { deleteSheet }
        .sheet(isPresented: $showingExport) {
            if let document = editor.document {
                SavedLayoutExportSheet(document: document, groups: appGroups, onCancel: { showingExport = false },
                    onExport: { showingExport = false; chooseExportDestination() })
            }
        }
        .sheet(isPresented: Binding(get: { updateAction != nil }, set: { if !$0 { updateAction = nil } })) {
            SavedLayoutUpdateConfirmation(name: updateLayoutName, turnsOffExtraWindows: updateTurnsOffExtraWindows,
                onCancel: { updateAction = nil }, onUpdate: confirmUpdate)
        }
        .sheet(isPresented: Binding(get: { editor.pendingImport != nil }, set: { if !$0 { editor.pendingImport = nil } })) {
            SavedLayoutImportSheet(editor: editor, groups: appGroups, onImport: {
                completeImport()
            }, onCancel: { editor.pendingImport = nil })
        }
        // A plan belongs to one layout. Opening another, or editing this one, drops it.
        .onChange(of: editor.url) { old, _ in if !isApplying { resetApplyGroup(isFirstLayout: old == nil); refreshPagePlan() } }
        // A plan or result describes the layout as it was. Any edit or reload makes it stale, so the
        // group returns to Apply (a run in progress keeps going).
        .onChange(of: editor.document) { old, _ in resetApplyGroup(isFirstLayout: old == nil); refreshTarget() }
        .onChange(of: editor.entries) { model?.savedLayoutActions.checkForChanges() }
        .task { initializePage() }
        .task(id: preferenceAppIDs) { resolvePageApplications() }
        .task(id: isEditing) {
            guard isEditing else { return }
            paletteApplications = await Self.paletteApplications(paletteSource)
        }
    }

    /// The palette's running and installed apps by bundle ID.
    static func paletteApplications(_ source: SavedLayoutPaletteSource) async -> [String: ApplicationChoice] {
        let running = source.running()
        return applicationIndex(running + (await source.installed()))
    }

    /// Apps by bundle ID. The first app listed for an ID wins.
    static func applicationIndex(_ apps: [ApplicationChoice]) -> [String: ApplicationChoice] {
        apps.reduce(into: [:]) { result, app in if result[app.id] == nil { result[app.id] = app } }
    }

    /// The page's own lookup, then the palette's apps.
    private var knownApplications: [String: ApplicationChoice] {
        applications.merging(paletteApplications) { resolved, _ in resolved }
    }

    private var observedPage: some View {
        pageContents
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Saved layout editor")
        // Read the bindings again each time the page opens, so a fixed or replaced file is noticed without relaunch.
        .onAppear { displayTriggers?.load(); refreshTarget() }
        .onChange(of: model?.activeDisplayID) { refreshTarget() }
        .onChange(of: retainedDisplayID) { refreshTarget() }
        .onChange(of: target.selectionID) { refreshPagePlan() }
        .onChange(of: model?.savedLayoutApplier?.planRevision) {
            groupsIntegration.section?.refresh(notify: false)
            refreshPagePlan()
        }
        .onChange(of: model?.savedLayoutInventoryRevision) {
            pagePlan.inventoryChanged { refreshPagePlan() }
        }
        .onDisappear { pagePlan.cancel() }
        .settingsSearchOpens($searchShowsBindings) { reveals, _ in reveals.contains(.displayBinding) ? true : nil }
        .settingsSearchOpens($showsFileDetails) { reveals, _ in reveals.contains(.layoutFileDetails) ? true : nil }
        .onChange(of: settingsSearch?.sheet, initial: true) { _, sheet in
            guard sheet == .newLayout else { return }
            settingsSearch?.sheetOpened()
            if canCreate, !creation.isDraft { creation.openSetup() }
        }
        .background { SavedLayoutTargetWindowObserver(onBecameKey: refreshTarget).allowsHitTesting(false) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            refreshTarget()
        }
    }

    func initializePage() {
        if groupsIntegration.section == nil, let model {
            groupsIntegration.section = AppGroupsSectionModel(store: model.appGroupsStore,
                editor: appGroupsEditorBridge, didChange: { [weak model] in model?.savedLayoutApplier?.appGroupsDidLoad() })
        }
        if session == nil, let applier = model?.savedLayoutApplier {
            ownedSession = SavedLayoutApplySession(applier: applier, positions: { [editor] in editor.positionContext })
        }
        editor.refreshLibrary()
        if !editor.isDirty, let entry = editor.entries.first(where: { $0.lastPathComponent == lastRunFile }),
           editor.url != entry {
            _ = editor.load(entry)
        } else if editor.document == nil {
            let entry = editor.entries.first
            if let entry { _ = editor.load(entry) }
        }
        _ = adoptRun(of: lastRunFile)
    }
    var appGroupsEditorBridge: AppGroupsEditorBridge {
        AppGroupsEditorBridge(
            hasUnsavedChanges: { [editor] in editor.hasUnsavedChanges },
            save: { [editor] in
                guard editor.save() else {
                    throw SavedLayoutFileError(message: editor.message ?? "Couldn’t save the layout.")
                }
            },
            discard: { [editor] in _ = editor.discardChanges() },
            reload: { [editor] in _ = editor.reloadFromDisk(); editor.refreshLibrary() })
    }

    @discardableResult func completeImport() -> Bool {
        guard editor.completeImport(groups: model?.appGroupsStore) else { return false }
        groupsIntegration.section?.refresh(notify: false)
        model?.savedLayoutApplier?.appGroupsDidLoad()
        creation.finish(); resolvePageApplications()
        return true
    }

    private func resolvePageApplications() {
        var resolved: [String: ApplicationChoice] = [:]
        for id in Set(preferenceAppIDs) {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
               let choice = ApplicationCatalog.application(at: url) { resolved[id] = choice }
        }
        applications = resolved; applicationsResolved = true
    }

    private var pageContents: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The header actions sit in the header row, centred on the title and subtitle. Their caption
            // moves under the layout cards.
            HStack(alignment: .center) {
                SettingsPageHeader(destination: .savedLayouts)
                Spacer(minLength: 12)
                if !isEmptyLibrary {
                    HStack(spacing: SettingsSpacing.s2) { newLayoutButton(prominent: false); saveCurrentButton(prominent: false) }
                        .buttonBorderShape(.capsule)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, SettingsSpacing.s6).padding(.top, SettingsPageHeader.topInset)
            .padding(.bottom, SettingsSpacing.s2)
            SaveBlockedStrip().padding(.bottom, SettingsSpacing.s2)
            ScrollView {
                VStack(alignment: .leading, spacing: SavedLayoutPageMetrics.sectionSpacing) {
                    notices.settingsSearchRecedes()
                    if let model, model.savedLayoutActionFile != nil,
                       model.savedLayoutApplier?.lastDocument != editor.document {
                        SettingsGroup("Last Apply") { SavedLayoutPanelRun(model: model).padding(SettingsSpacing.s3) }
                    }
                    if isEmptyLibrary {
                        firstUse
                    } else {
                        VStack(alignment: .leading, spacing: SavedLayoutPageMetrics.sectionSpacing) {
                            if !isEditing { layoutStrip } else { headerActionsCaption }
                            if let document = editor.document {
                                if isEditing {
                                    editorArea(document).disabled(editor.hasInvalidSource || isApplying)
                                } else {
                                    selectedLayout(document)
                                }
                            }
                        }
                        .settingsSearchGroup("Layouts")
                        if editor.document != nil {
                            if !creation.isDraft, let file = editor.url?.lastPathComponent, let model {
                                SavedLayoutAnywhereSettings(model: model, file: file)
                            }
                            if !creation.isDraft, let displayTriggers {
                                DisclosureGroup(isExpanded: Binding(get: { bindingsExpanded || searchShowsBindings }, set: {
                                    bindingsExpanded = $0
                                    searchShowsBindings = false
                                })) {
                                    DisplayTriggerCard(editor: editor, store: displayTriggers, model: model, onApply: { display in
                                        if let document = editor.document { apply(document, on: display) }
                                    })
                                } label: {
                                    HStack(alignment: .firstTextBaseline, spacing: SettingsSpacing.s2) {
                                        SettingsSearchTitle("Automatic Apply", kind: .group)
                                        Text(hasAutomaticApply(editor.url) ? "On" : "Off")
                                            .font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                                    }
                                }
                                .disclosureGroupStyle(SavedLayoutSectionDisclosureStyle())
                                .settingsSearchGroup("Automatic Apply")
                            }
                        }
                    }
                    if let section = groupsIntegration.section {
                        AppGroupsSection(model: section)
                    }
                    privacyDetails
                }
                .padding(.horizontal, SettingsSpacing.s6).padding(.top, SettingsSpacing.s3).padding(.bottom, SettingsSpacing.s5)
            }
            .modifier(SettingsScrollEdgeFade())
        }
    }

    // MARK: Notices

    @ViewBuilder private var notices: some View {
        if model?.hasAccessibilityPermission != true {
            NoticeBanner(.warning, title: "Accessibility access is off",
                message: "New Layout and editing work without access. Save Current Layout and Apply need it.",
                action: .init(title: "Open Accessibility Settings…", perform: { model?.openAccessibilitySettings() }))
        }
        if let error = editor.libraryError { status(error, warning: true) }
        editorMessageNotice
        if editor.hasInvalidSource {
            HStack(spacing: SettingsSpacing.s2) {
                if let rejected = editor.rejectedURL {
                    Button("Reload Rejected File") { request(.reload(rejected)) }
                }
                Button("Return to Last Valid Layout") { editor.returnToLastValid() }
            }
            .buttonBorderShape(.capsule)
            .padding(.horizontal, SettingsMetrics.groupEdgeInset)
        }
    }

    /// Shared by the page and name sheet so feedback has the same severity in both places.
    @ViewBuilder var editorMessageNotice: some View {
        if let message = editor.message { status(message, warning: editor.messageStatus?.kind == .bad) }
    }

    // MARK: First use

    var isEmptyLibrary: Bool { editor.document == nil && editor.entries.isEmpty }

    private var firstUse: some View {
        SettingsGroup("Create your first layout") {
            HStack(alignment: .top, spacing: SavedLayoutPageMetrics.firstUseGap) {
                firstUseChoice(title: "Keep what is on screen", detail: "Save the apps and window positions on this desktop. Apply can reopen apps and bring their windows here from other desktops.") {
                    saveCurrentButton(prominent: true)
                }
                firstUseChoice(title: "Build your own", detail: "Start empty, choose a mode and shape, then add apps.") {
                    newLayoutButton(prominent: false)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(SavedLayoutPageMetrics.firstUseGap)
            HStack {
                Button("Import JSON…", action: importFile)
                Spacer(minLength: SettingsSpacing.s3)
                // Save Current Layout reads this screen.
                if showsDisplayPicker { displayPicker }
            }
            .padding(.horizontal, SettingsMetrics.rowInset)
            .frame(minHeight: SettingsMetrics.rowMinHeight)
            if let reason = target.unavailableReason { NoticeBanner(.warning, title: reason) }
        }
        .buttonBorderShape(.capsule)
        .font(SettingsFont.body)
    }

    /// One of the two ways to start: a tile with its title, caption, and button, as today.
    private func firstUseChoice<Action: View>(title: String, detail: String, @ViewBuilder action: () -> Action) -> some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
            action()
            Text(title).font(SettingsFont.headline).foregroundStyle(SettingsColor.text1).padding(.top, SettingsSpacing.s1)
            Text(detail).font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(SavedLayoutPageMetrics.firstUseTilePadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SettingsColor.neutralChoice, in: RoundedRectangle.settings(SettingsRadius.tile))
    }

    var canCreate: Bool { !isApplying }

    @ViewBuilder private func newLayoutButton(prominent: Bool) -> some View {
        let button = Button(action: creation.openSetup) {
            Label("New Layout", systemImage: "rectangle.split.2x2")
        }.disabled(!canCreate).help(isApplying ? "Wait until Apply finishes." : "Start from an empty arrangement and choose the apps.")
        if prominent { button.buttonStyle(.borderedProminent) } else { button }
    }

    // MARK: Layout cards

    /// Every layout as a picture with its own Apply button. The display choice above the cards is the one for all of them.
    private var layoutStrip: some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
            // An Apply blocker is one notice directly above the cards and their Apply buttons.
            if let reason = target.unavailableReason, !creation.isDraft, !isApplying {
                NoticeBanner(.warning, title: reason).settingsFrameProbe("apply-blocker")
            }
            HStack(spacing: SettingsSpacing.s3) {
                SettingsSearchTitle("Layouts", kind: .group).font(SettingsFont.headline).foregroundStyle(SettingsColor.text1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                displayPicker
                if editor.entries.count > SavedLayoutPageMetrics.searchMinimum || !search.isEmpty {
                    SettingsSearchField("Find a layout", text: $search)
                        .frame(maxWidth: SavedLayoutPageMetrics.searchWidth)
                }
            }
            .padding(.leading, SettingsMetrics.groupEdgeInset)
            .settingsFrameProbe("layout-title-row")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: SavedLayoutPageMetrics.cardMinWidth, maximum: SavedLayoutPageMetrics.cardMaxWidth),
                                         spacing: SettingsSpacing.s2, alignment: .top)],
                      alignment: .leading, spacing: SettingsSpacing.s2) {
                    if editor.url == nil, let document = editor.document {
                        layoutCard(document: document, name: document.name, url: nil, selected: true)
                    }
                    ForEach(filteredEntries, id: \.self) { url in
                        // The open layout shows the draft, so the card follows unsaved edits.
                        let open = editor.selectedLibraryURL == url
                        layoutCard(document: open ? editor.document : editor.entryDocuments[url],
                                   name: open ? (editor.document?.name ?? editor.entryNames[url] ?? url.lastPathComponent) : editor.entryNames[url] ?? url.lastPathComponent,
                                   url: url, selected: open)
                    }
            }
            .padding(SettingsRadius.group - SettingsRadius.tile)
            .settingsSearchCard("Layouts")
            .padding(SettingsRadius.tile - SettingsRadius.group)
            if filteredEntries.isEmpty, !search.isEmpty {
                Text("No layouts match “\(search)”.").font(SettingsFont.body).foregroundStyle(SettingsColor.text2)
                    .padding(.horizontal, SettingsMetrics.groupEdgeInset)
            }
            // No vertical fixedSize: measured at zero width it reports one word per line.
            SettingsPageLink("Select a layout to see its details. Apply can open apps and bring windows here from other desktops. To save all desktops, use [Workspaces](page).") {
                model?.requestedSettingsDestination = .workspaces
            }
            .lineLimit(2)
            .padding(.horizontal, SettingsMetrics.groupEdgeInset)
        }
    }

    /// The caption of the header's New Layout and Save Current Layout, at the top of the editor.
    private var headerActionsCaption: some View {
        SettingsPageLink("Save Current Layout adds a new layout from this desktop. New Layout starts empty. To save all desktops, use [Workspaces](page).") {
            model?.requestedSettingsDestination = .workspaces
        }
        .lineLimit(2)
        .padding(.horizontal, SettingsMetrics.groupEdgeInset)
    }

    var filteredEntries: [URL] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return editor.entries.filter { query.isEmpty || (editor.entryNames[$0] ?? $0.lastPathComponent).localizedStandardContains(query) }
    }

    private func layoutCard(document: SavedLayoutDocument?, name: String, url: URL?, selected: Bool) -> some View {
        Button {
            guard let url, !selected else { return }
            request(.open(url))
        } label: {
            // A choice tile, as the desktops in Workspaces: neutral at rest, the soft accent fill and ring when open.
            VStack(alignment: .leading, spacing: 6) {
                Color.clear.aspectRatio(16 / 10, contentMode: .fit)
                    .overlay {
                        if let document { LayoutPicture(document: document) }
                        else {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 20))
                                .foregroundStyle(SettingsColor.attention)
                        }
                    }
                    .background(SettingsColor.fill)
                    .clipShape(.settings(PictureChoiceMetrics.pictureRadius))
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: SettingsSpacing.s1) {
                        Text(name).font(SettingsFont.control.weight(selected ? .semibold : .medium)).foregroundStyle(SettingsColor.text1)
                            // Similar names often differ at the end.
                            .lineLimit(1).truncationMode(.middle)
                        // Automatic Apply is a small accent bolt after the name.
                        if hasAutomaticApply(url) {
                            Image(systemName: "bolt.fill").font(SettingsFont.small).foregroundStyle(Color.accentColor)
                                .help("Applies when its displays connect.").accessibilityLabel("Automatic")
                        }
                    }
                    Text(cardSummary(document, unsaved: url == nil || (selected && editor.isDirty), problem: url.flatMap { editor.entryProblems[$0] }))
                        .font(SettingsFont.caption)
                        .foregroundStyle(document == nil ? SettingsColor.attention : SettingsColor.text2)
                        .lineLimit(document == nil ? 3 : 1)
                        .allowsTightening(true)
                        .minimumScaleFactor(0.9)
                        // Apply sits beside this line, so the name has the whole width.
                        .padding(.trailing, document == nil || creation.isDraft ? 0 : SavedLayoutPageMetrics.cardApplyWidth)
                        .frame(minHeight: SavedLayoutPageMetrics.cardApplyHeight)
                }
                .padding(.horizontal, PictureChoiceMetrics.padding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding([.top, .horizontal], PictureChoiceMetrics.padding)
            .padding(.bottom, PictureChoiceMetrics.bottomPadding)
        }
        .buttonStyle(SettingsChoiceButtonStyle(isSelected: selected))
        .help(name)
        .accessibilityLabel(name + (selected ? ", open" : ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            if selected { fileMenuItems }
            else if let url {
                Button("Open") { request(.open(url)) }
                Button("Update from Current Desktop") { request(.updateFromFile(url)) }
                    .disabled(!canCapture || document == nil)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let document, !creation.isDraft {
                cardApply(document, url: url, selected: selected)
                    .padding(.trailing, SettingsSpacing.s2).padding(.bottom, PictureChoiceMetrics.bottomPadding)
            }
        }
    }

    /// Apply sits on the layout that it applies. The open layout has the page's one prominent button.
    @ViewBuilder private func cardApply(_ document: SavedLayoutDocument, url: URL?, selected: Bool) -> some View {
        if selected, isApplying, isBeingApplied(document) {
            ProgressView().controlSize(.small).frame(height: SavedLayoutPageMetrics.cardApplyHeight)
                .padding(.trailing, SettingsSpacing.s3).accessibilityLabel(applyingStatus(document))
        } else {
            let button = Button("Apply") { applyCard(url) }
                .controlSize(.small).buttonBorderShape(.capsule)
                .disabled(!canApplyCard(document, selected: selected))
                .help(target.unavailableReason ?? (model?.hasAccessibilityPermission != true ? "Apply needs Accessibility access." : "Bring its windows to the current desktop."))
                .accessibilityLabel("Apply " + document.name)
            if selected { button.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).settingsFrameProbe("apply") }
            else { button }
        }
    }

    func canApplyCard(_ document: SavedLayoutDocument, selected: Bool) -> Bool {
        if selected { return canApply(document) }
        return session != nil && model?.hasAccessibilityPermission == true && !document.slots.isEmpty && !isApplying && target.unavailableReason == nil
    }

    /// Opens the layout of the card and applies it. Unsaved edits of the open layout ask first, as they do for a click.
    func applyCard(_ url: URL?) {
        guard let url, editor.selectedLibraryURL != url else {
            if let document = editor.document { apply(document) }
            return
        }
        request(.open(url, applying: true))
    }

    var isEditing: Bool { editing || creation.isDraft }
    func hasAutomaticApply(_ url: URL?) -> Bool {
        guard let url else { return false }
        return displayTriggers?.trigger(for: url.lastPathComponent)?.enabled == true
    }

    func cardSummary(_ document: SavedLayoutDocument?, unsaved: Bool, problem: String? = nil) -> String {
        guard let document else { return problem ?? "Unreadable file" }
        if unsaved { return creation.isDraft ? "Draft · Not saved" : "\(document.mode.title) · Unsaved" }
        // A floating window has a position but no pane. Each tab has its own window.
        if document.mode == .manual || !document.floats.isEmpty {
            let count = document.slots.count
            return "\(document.mode.title) · \(count) \(count == 1 ? "window" : "windows")"
        }
        let count = SavedLayoutCanvasGeometry.panes(document).count
        return "\(document.mode.title) · \(count) \(count == 1 ? "pane" : "panes")"
    }

    private var isApplying: Bool {
        if model?.savedLayoutApplier?.isApplying == true { return true }
        if case .applying = session?.phase { return true }
        return false
    }
    /// Keep progress and recovery on the run's desktop until a new Apply or document releases it.
    private var retainedDisplayID: DisplayID? {
        if isApplying { return session?.preview?.displayID ?? session?.owner?.desktop.displayID }
        guard let owner = session?.owner, owner.document == editor.document, session?.run != nil else { return nil }
        let hasRecovery = owner.document.slots.contains { slot in
            switch session?.state(forSlot: slot.id) {
            case .failed, .needsChoice: true
            default: false
            }
        }
        return session?.canUndo == true || hasRecovery ? owner.desktop.displayID : nil
    }
    var displayID: DisplayID? { targetOverride?.displayID ?? retainedDisplayID ?? target.displayID }
    func refreshTarget() {
        target.refresh(current: { model?.savedLayoutApplier?.currentDisplayID() },
            displays: model?.availableDisplays ?? [], retaining: targetOverride?.displayID ?? retainedDisplayID,
            live: readTargetDisplays())
        refreshPagePlan()
    }
    func refreshPagePlan() {
        guard !isApplying else { return }
        let id = targetOverride?.displayID ?? target.selectionID
        let identity = target.picked.map { "\($0.uuid)|\($0.vendor)|\($0.model)|\($0.serial)" }
        pagePlan.refresh(document: editor.document, displayID: id, identity: identity,
            displays: model?.availableDisplays ?? [], unavailable: target.unavailableReason, disconnectedArea: target.pickedWorkArea) { document, display in
                guard let applier = model?.savedLayoutApplier else { throw SavedLayoutFileError(message: "Preview unavailable.") }
                let choices = session?.preview?.document == document && session?.preview?.displayID == display ? session?.choices ?? [:] : [:]
                return try applier.preview(document, displayID: display, choices: choices, positions: editor.positionContext)
            }
    }
    func apply(_ document: SavedLayoutDocument, on explicit: DisplayID? = nil) {
        guard !isApplying else { session?.refuseApplyingAction(); return }
        guard let id = target.prepareApply(current: { model?.savedLayoutApplier?.currentDisplayID() },
            displays: model?.availableDisplays ?? [], explicit: explicit ?? targetOverride?.displayID,
            live: readTargetDisplays()) else {
            if explicit == nil, targetOverride == nil, let reason = target.unavailableReason {
                session?.refuseTarget(reason)
                return
            }
            // Keep the applier's inline error for an explicit binding that disappeared.
            session?.apply(document: document, displayID: explicit ?? targetOverride?.displayID)
            return
        }
        // The words about the last save, such as "Choose Apply", are over.
        if editor.messageStatus?.kind != .bad { editor.message = nil }
        // Publish the click's fresh destination before the session starts its preview and run.
        model?.settingsSavedLayoutApplyStarted()
        session?.apply(document: document, displayID: id)
    }
    private var targetDesktop: SavedLayoutDesktop? {
        if let targetOverride { return targetOverride }
        guard let state = try? model?.savedLayoutApplier?.placementSnapshot(),
              let id = displayID, state.displays.contains(where: { $0.id == id }),
              let space = state.observation.currentSpace(on: id) else { return nil }
        return .init(displayID: id, spaceID: space)
    }
    private var targetName: String {
        if let targetNameOverride { return targetNameOverride }
        if let name = target.name(for: displayID) { return name }
        guard let id = displayID else { return "No display available" }
        guard let screen = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.stringValue == id.rawValue }) else { return "Display unavailable" }
        return screen.localizedName
    }
    func ownsSelection(_ document: SavedLayoutDocument) -> Bool {
        guard let owner = session?.owner, let targetDesktop, isApplying || session?.run != nil else { return false }
        return owner.document == document && owner.desktop == targetDesktop && (owner.fileURL == nil || owner.fileURL == editor.url)
    }
    func showsUndoApply(_ document: SavedLayoutDocument) -> Bool { ownsSelection(document) && session?.canUndo == true }
    func applyingStatus(_ document: SavedLayoutDocument) -> String {
        guard let applier = model?.savedLayoutApplier else { return ownsSelection(document) ? "Applying…" : "Another layout is applying…" }
        if applier.isCapturing || applier.waitingRequest == .capture { return "Saving layout…" }
        if applier.waitingRequest == .apply, !applier.isApplying || applier.isRestoring || applier.isUndoing {
            return applier.waitingName == "“\(document.name)”" ? "This layout comes next…" : "Another layout comes next…"
        }
        if applier.isUndoing { return "Undoing…" }
        // Restore Setup uses the same steps.
        if applier.isRestoring { return "Arranging windows…" }
        return isBeingApplied(document) ? "Applying…" : "Another layout is applying…"
    }
    private func isBeingApplied(_ document: SavedLayoutDocument) -> Bool {
        guard let applier = model?.savedLayoutApplier else { return ownsSelection(document) }
        return !applier.isRestoring && applier.applyingDocument == document
    }
    func canApply(_ document: SavedLayoutDocument) -> Bool {
        session != nil && model?.hasAccessibilityPermission == true && !document.slots.isEmpty && !editor.hasInvalidSource && !isApplying && target.unavailableReason == nil
    }

    func targetContext(_ document: SavedLayoutDocument) -> String {
        guard ownsSelection(document) else { return "Current desktop" }
        return (isApplying ? "" : "Last apply: ") + targetName + " · Current desktop"
    }
    func pickDisplay(_ id: DisplayID) {
        guard !isApplying else { return }
        target.pick(id, retaining: retainedDisplayID)
        refreshPagePlan()
    }
    func followFocusedWindow() {
        guard !isApplying else { return }
        let refusal = target.unavailableReason
        target.followFocusedWindow(current: { model?.savedLayoutApplier?.currentDisplayID() },
            displays: model?.availableDisplays ?? [], retaining: retainedDisplayID, live: readTargetDisplays())
        if let refusal { session?.clearTargetRefusal(refusal) }
    }
    var showsDisplayPicker: Bool { target.liveDisplays.count > 1 || target.picked != nil }
    private var pickerDisplayID: DisplayID? { isApplying ? displayID : target.selectionID }
    var pickerName: String {
        if !isApplying, case let .disconnected(name) = target.selection {
            return name.isEmpty ? "Disconnected" : "Disconnected — " + name
        }
        let name = target.name(for: pickerDisplayID) ?? targetName
        return !isApplying && target.picked == nil ? name + " (current screen)" : name
    }
    @ViewBuilder private var displayPicker: some View {
        if showsDisplayPicker {
            HStack(spacing: 6) {
                Text("On:").foregroundStyle(SettingsColor.text2)
                Menu {
                    Picker("Screen", selection: Binding(get: { target.selection }, set: { choice in
                        switch choice {
                        case .following: followFocusedWindow()
                        case let .picked(id): pickDisplay(id)
                        case .disconnected: break
                        }
                    })) {
                        ForEach(target.choices, id: \.self) { choice in
                            switch choice {
                            case .following:
                                Text("Follow Focused Window").tag(choice)
                            case let .picked(id):
                                Text(target.name(for: id) ?? "Display").tag(choice)
                            case .disconnected:
                                Text(pickerName).tag(choice).disabled(true)
                            }
                        }
                    }
                    .pickerStyle(.inline).labelsHidden()
                } label: { Text(pickerName) }
                .menuStyle(.borderedButton)
                .buttonBorderShape(.capsule)
            }
            .fixedSize().disabled(isApplying)
            .help(target.unavailableReason ?? "Choose a screen or follow the focused window for the next Apply.")
        } else {
            Text("On: " + pickerName).font(SettingsFont.body).foregroundStyle(SettingsColor.text2).fixedSize()
        }
    }

    /// The round More button that opens the layout's file menu, on the page and in the editor.
    private var fileMenuButton: some View {
        Menu { fileMenuItems } label: { Image(systemName: "ellipsis") }
            .menuStyle(.button).buttonStyle(.bordered).buttonBorderShape(.circle)
            .menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Layout file actions")
    }

    private func selectedLayout(_ document: SavedLayoutDocument) -> some View {
        let owns = ownsSelection(document)
        let states: [String: SavedLayoutSlotStatus] = owns ? Dictionary(uniqueKeysWithValues: document.slots.compactMap { slot in
            session?.state(forSlot: slot.id).map { state in
                return (slot.id, state)
            }
        }) : [:]
        return VStack(alignment: .leading, spacing: SettingsSpacing.s3) {
            HStack(spacing: SettingsSpacing.s2) {
                Text(document.name).font(SettingsFont.itemTitle).foregroundStyle(SettingsColor.text1)
                    .lineLimit(1).help(document.name)
                if editor.isDirty { SettingsPill("Unsaved changes", tint: SettingsColor.attention) }
                Spacer(minLength: 8)
                if editor.isDirty {
                    Button("Save Changes") { _ = editor.save() }.disabled(editor.hasInvalidSource)
                }
                Button("Edit Layout") { editing = true }.disabled(isApplying || editor.hasInvalidSource)
                fileMenuButton.disabled(isApplying)
            }
            .buttonBorderShape(.capsule)
            .padding(.horizontal, SettingsMetrics.groupEdgeInset)
            SettingsGroup {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: SavedLayoutPageMetrics.previewGap) {
                        previewArtwork(document, states: states, owns: owns).frame(width: SavedLayoutPageMetrics.previewWidth)
                        applyPlanLines.frame(minWidth: 220, maxWidth: .infinity, alignment: .leading).padding(.top, SettingsSpacing.s1)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        previewArtwork(document, states: states, owns: owns)
                        applyPlanLines
                    }
                }
                .padding(SettingsSpacing.s3)
                applyResult(document, states: states)
                layoutSwitchRows(document)
            }
            .toggleStyle(.switch)
            if let problem = session?.problem { NoticeBanner(.warning, title: problem).settingsFrameProbe("apply-problem") }
        }.font(SettingsFont.body)
    }
    /// What Apply will do, what it does now or what it did, with Undo.
    private func applyResult(_ document: SavedLayoutDocument, states: [String: SavedLayoutSlotStatus]) -> some View {
        HStack(spacing: SettingsSpacing.s4) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: SettingsSpacing.s2) {
                    if isApplying { ProgressView().controlSize(.small).accessibilityHidden(true) }
                    Text(isApplying ? applyingStatus(document) : pageStatus(document, states: states))
                        .font(SettingsFont.body).foregroundStyle(SettingsColor.text1)
                }
                Text(pageDetail(document)).font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                    .fixedSize(horizontal: false, vertical: true)
                if ownsSelection(document) { Text(targetContext(document)).font(SettingsFont.caption).foregroundStyle(SettingsColor.text2) }
            }
            Spacer(minLength: 8)
            if showsUndoApply(document) {
                Button("Undo Apply") { session?.undo() }.disabled(isApplying).buttonBorderShape(.capsule)
                    .settingsFrameProbe("undo-apply")
            }
        }
        .padding(.horizontal, SettingsMetrics.rowInset).padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(minHeight: SettingsMetrics.rowMinHeight)
    }
    private func previewArtwork(_ document: SavedLayoutDocument, states: [String: SavedLayoutSlotStatus], owns: Bool) -> some View {
        SavedLayoutPagePreview(document: document, applications: applications, workArea: isApplying ? (session?.preview?.workArea ?? pagePlan.workArea) : pagePlan.workArea, states: states,
                            choice: { slot, dismiss in slotChooser(slot, document: document, onChosen: dismiss) }, appGroups: appGroups)
    }

    /// What the last Apply of this layout did. Windows can have changed since then.
    private var lastPresentation: SavedLayoutPlanPresentation? {
        guard session?.choices.isEmpty != false, let document = editor.document, ownsSelection(document) else { return nil }
        return session?.run?.planPresentation
    }

    private var planPresentation: SavedLayoutPlanPresentation? {
        if let lastPresentation { return lastPresentation }
        return pagePlan.presentation(groups: appGroups, resolvedBundleIDs: model?.appGroupsStore.resolvedBundleIDs ?? [:],
            name: { applications[$0]?.name ?? "An app that is not installed" },
            displayName: { target.name(for: $0) ?? "Display" })
    }

    @ViewBuilder private var applyPlanLines: some View {
        if !isApplying, let presentation = planPresentation {
            VStack(alignment: .leading, spacing: 6) {
                SettingsOverline((lastPresentation == nil ? "When applied on " : "Last apply on ") + (target.name(for: lastPresentation == nil ? target.selectionID : session?.run?.displayID) ?? targetName))
                ForEach(Array(presentation.lines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(SettingsFont.control).foregroundStyle(SettingsColor.text1)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(presentation.issues.enumerated()), id: \.offset) { _, issue in
                    Text(issue.message).font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                }
            }
        }
        if let problem = pagePlan.problem, target.unavailableReason == nil {
            Text(problem).font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
        }
    }

    /// True when `applyPlanLines` draws anything, so the editor shows its plan group only with content.
    var showsPlanLines: Bool {
        (!isApplying && planPresentation != nil) || (pagePlan.problem != nil && target.unavailableReason == nil)
    }

    /// The layout's switches. The editor draws them with small switches, as its other controls are small.
    @ViewBuilder private func layoutSwitches(_ document: SavedLayoutDocument, compact: Bool = false) -> some View {
        // A group without a row still draws its box.
        if document.mode == .bento || document.hasFollowedPane {
            SettingsGroup { layoutSwitchRows(document) }.toggleStyle(.switch).controlSize(compact ? .small : .regular)
        }
    }

    @ViewBuilder private func layoutSwitchRows(_ document: SavedLayoutDocument) -> some View {
        if document.mode == .bento {
            SettingsRow("Add extra windows as panes", caption: "Off: other windows on the desktop float.") {
                Toggle("", isOn: Binding(get: { document.extraWindows == .addAsPanes },
                    set: { on in editor.edit { $0.extraWindows = on ? .addAsPanes : .float } })).labelsHidden()
            }
        }
        if document.hasFollowedPane {
            SettingsRow("Keep this layout for new windows", caption: "After Apply, a new window of these apps fills its empty pane.") {
                Toggle("", isOn: Binding(get: { document.keepForNewWindows },
                    set: { on in editor.edit { $0.keepForNewWindows = on } })).labelsHidden()
            }
        }
    }

    /// Apply cannot run: Accessibility access is off, or the chosen screen is not connected. The page then says so
    /// instead of "Ready to apply"; the notice above the title row or the detail line gives the reason.
    var isApplyBlocked: Bool {
        model?.hasAccessibilityPermission == false || target.unavailableReason != nil
    }

    func pageStatus(_ document: SavedLayoutDocument, states: [String: SavedLayoutSlotStatus]) -> String {
        if let applier = model?.savedLayoutApplier, applier.isCapturing || applier.waitingRequest == .capture { return "Saving layout…" }
        if isApplying, session?.isStarting == true || model?.savedLayoutApplier?.isRunning == false { return "Applying…" }
        guard ownsSelection(document) else {
            if isApplyBlocked { return "Not available" }
            return pagePlan.problem == nil ? "Ready to apply" : "Preview unavailable"
        }
        if isApplying { return "Applying…" }
        if let run = session?.run, run.planPresentation == nil, run.result.placed == 0 { return run.status.rawValue }
        if states.values.contains(where: { SavedLayoutPagePreview.needsRecovery($0) }) { return "Some windows need attention" }
        if let run = session?.run {
            if run.planPresentation?.alreadyArranged == true { return run.presentation.title }
            return run.status.rawValue
        }
        return "Ready to apply"
    }
    func pageDetail(_ document: SavedLayoutDocument) -> String {
        if ownsSelection(document), let reason = session?.undoUnavailableReason { return reason }
        if ownsSelection(document), let session, let run = session.run, !isApplying {
            if let presentation = run.planPresentation {
                if presentation.hasNothingToApply, !presentation.issues.isEmpty { return run.presentation.pillDetail }
                return presentation.pageDetail(movedSlots: run.result.movedSlots)
            }
            let states = document.slots.compactMap { session.state(forSlot: $0.id) }
            let placed = run.result.placed
            // The layout stopped before it had a plan. The reason says more than the counts.
            if placed == 0, let issue = run.presentation.issues.first { return issue.message }
            let skipped = states.filter { $0 == .skipped }.count
            let attention = max(0, document.slots.count - placed - skipped)
            var parts = ["\(placed) placed"]
            if attention > 0 { parts.append("\(attention) \(attention == 1 ? "needs" : "need") attention") }
            if skipped > 0 { parts.append("\(skipped) skipped") }
            return parts.joined(separator: " · ")
        }
        if model?.hasAccessibilityPermission != true { return "Apply and Save Current Layout need Accessibility access. Editing and export do not." }
        if target.unavailableReason != nil { return "Choose a connected display to apply this layout." }
        if !isApplying, pagePlan.problem != nil { return "Apply checks the desktop again before moving any windows." }
        // Undo sends a window back to another display only when Apply moved it straight from there. When Apply also
        // had to bring or open other windows, that one can come with them and stays.
        return (model?.availableDisplays.count ?? 1) > 1
            ? "Undo restores positions and reverses direct moves between displays. Apps stay open. Windows from other desktops stay here."
            : "Undo restores the arrangement. Apps stay open and windows from other desktops stay here."
    }
    func slotChooser(_ slot: String, document: SavedLayoutDocument, onChosen: @escaping () -> Void = {}) -> AnyView? {
        guard !isApplying, let preview = pagePlan.preview, preview.document == document, preview.problem == nil,
              let row = preview.rows.first(where: { $0.id == slot }), row.choiceWindows.count > 1 else { return nil }
        // The pane can show a different app until the chosen window arrives.
        let name = model?.savedLayoutApplier?.windowApplicationName(row.choiceWindows[0]) ?? row.appName
        let sources = Set(row.choiceWindows.map(\.displayID)).subtracting([preview.displayID])
        let names = Dictionary(uniqueKeysWithValues: sources.map { ($0, target.name(for: $0) ?? "another display") })
        return AnyView(SavedLayoutWindowChoiceList(appName: name, windows: row.choiceWindows, sources: names,
            chosen: session?.choices[slot]) { window in chooseWindow(window, forSlot: slot, document: document, onChosen: onChosen) })
    }
    func chooseWindow(_ window: WindowID, forSlot slot: String, document: SavedLayoutDocument, onChosen: () -> Void = {}) {
        guard !isApplying, let preview = pagePlan.preview, preview.document == document else { return }
        session?.review(document: document, displayID: preview.displayID)
        if session?.choose(window: window, forSlot: slot) == true, let value = session?.preview {
            pagePlan.updateChoices(from: value)
            onChosen()
        }
    }

    // MARK: Editor

    private func editorArea(_ document: SavedLayoutDocument) -> some View {
        SavedLayoutCanvasView(
            editor: editor, document: document,
            overlayAppearance: model?.configuration.overlayAppearance ?? .init(),
            dividerThickness: model?.configuration.dividerThickness ?? 6,
            paletteSource: paletteSource,
            header: AnyView(VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
                VStack(alignment: .leading, spacing: 2) {
                    titleRow(document)
                    Text(document.mode == .tabbed
                         ? "Fills the current desktop of one screen. Turn off Stage Manager for Tabbed."
                         : "Fills the current desktop of one screen.")
                        .font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, SettingsMetrics.groupEdgeInset)
                modeRow(document)
                layoutSwitches(document, compact: true)
            }),
            side: AnyView(sideCard(document)),
            accessory: showsPlanLines ? AnyView(SettingsGroup {
                VStack(alignment: .leading, spacing: 0) { applyPlanLines }
                    .padding(.horizontal, SettingsMetrics.rowInset).padding(.vertical, SettingsSpacing.s3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }) : nil,
            interaction: canvasInteraction, appGroups: appGroups
        )
    }

    private func titleRow(_ document: SavedLayoutDocument) -> some View {
        let name = Text(document.name).font(SettingsFont.itemTitle).foregroundStyle(SettingsColor.text1)
            .lineLimit(1).truncationMode(.tail)
            .help(document.name).textSelection(.enabled)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                name
                editorShape(document)
                editorSaveStatus
                Spacer(minLength: 8)
                editorActions
            }
            // The proportions panel can leave too little room for the name and the whole Save Layout label.
            VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
                HStack(spacing: 8) { name; editorSaveStatus }
                HStack(spacing: 8) {
                    editorShape(document)
                    Spacer(minLength: 8)
                    editorActions
                }
            }
        }
        .buttonBorderShape(.capsule)
        .font(SettingsFont.body)
        .frame(minHeight: SettingsMetrics.controlHeight + SettingsSpacing.s2)
    }

    @ViewBuilder private func editorShape(_ document: SavedLayoutDocument) -> some View {
        if document.mode != .manual, let layout = document.layout { shapeMenu(layout) }
    }

    @ViewBuilder private var editorSaveStatus: some View {
        if editor.isDirty || editor.url == nil {
            SettingsPill(editor.url == nil ? "Not saved yet" : "Unsaved changes", tint: SettingsColor.attention)
        }
    }

    private var editorActions: some View {
        HStack(spacing: 8) {
            if creation.isDraft {
                Button("Cancel") { request(.cancelDraft) }
                Button("Save Layout") {
                    if creation.save(editor: editor) { editing = false }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut("s", modifiers: .command)
                .disabled(editor.hasInvalidSource)
                .settingsFrameProbe("draft-save-layout")
            } else {
                Button("Done Editing") { editing = false }
                // Save is the editor's one primary button. Apply is not shown while editing.
                Button("Save") {
                    if editor.url == nil { showName(.saveAs) } else { editor.save() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(editor.hasInvalidSource || !(editor.isDirty || editor.url == nil))
                .keyboardShortcut("s", modifiers: .command)
            }
            fileMenuButton.settingsFrameProbe("editor-file-menu")
        }
        .fixedSize()
    }

    /// The five preset shapes, each with its layout icon as a template image (1.265 times the 14 pt menu size).
    static func shapeMenuItems(current: String? = nil, _ choose: @escaping (TabbedPreset) -> Void) -> [AnchoredMenuItem] {
        TabbedPreset.allCases.map { preset in
            let name = SavedLayoutCanvas.shape(SavedLayoutCanvas.presetLayout(preset, panes: [])).name
            return AnchoredMenuItem(
                title: name,
                image: LayoutGlyph.layout(preset).templateImage(canvasSize: CGFloat(LayoutGlyph.canvasSize(besideSymbolSize: 14))),
                isChecked: name == current
            ) { choose(preset) }
        }
    }

    /// The shape chip doubles as the preset chooser: a small capsule with the shape's layout icon, its name,
    /// and the pop-up chevron. A SwiftUI `Menu` drops item images, so the chip is a button that pops an
    /// AppKit menu whose items carry the layout icons, with the current shape checked.
    func shapeMenu(_ layout: SavedLayoutNode) -> some View {
        let shape = SavedLayoutCanvas.shape(layout)
        return Button {
            shapeMenuAnchor.show(Self.shapeMenuItems(current: shape.name) { request(.preset($0)) })
        } label: {
            HStack(spacing: 5) {
                if let preset = shape.preset {
                    LayoutGlyphView(.layout(preset), size: CGFloat(LayoutGlyph.canvasSize(besideSymbolSize: 11)))
                        .accessibilityHidden(true)
                }
                Text(shape.name).font(SettingsFont.control.weight(.medium))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold))
                    .foregroundStyle(SettingsColor.text2).accessibilityHidden(true)
            }
        }
        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small).fixedSize()
        .background { AnchoredMenuView(anchor: shapeMenuAnchor) }
        .help("Shape: \(shape.name). Choose a preset shape.")
        .accessibilityLabel("Shape: \(shape.name)")
    }

    @ViewBuilder var fileMenuItems: some View {
        Button("Update from Current Desktop") { request(.updateFromDesktop) }
            .disabled(!canUpdate).help(updateUnavailableReason ?? captureHelp)
        if !isEditing { Button("Edit Layout") { editing = true }.disabled(isApplying || editor.hasInvalidSource) }
        if !isEditing, let runtime = model?.workspaceRuntime, let file = editor.url?.lastPathComponent {
            Button("Link to Workspace…") {
                guard let displayID else { return }
                runtime.showContinuity(on: displayID, suggestedFile: file, requiring: targetDesktop)
            }
            .disabled(isApplying || editor.isDirty || editor.hasInvalidSource || displayID == nil || model?.hasAccessibilityPermission != true)
        }
        Divider()
        Button("Import JSON…", action: importFile)
        Divider()
        Button("Rename…") { showName(.rename) }.disabled(editor.document == nil || editor.hasInvalidSource)
        Button("Duplicate…") { showName(.saveAs) }.disabled(editor.document == nil || editor.hasInvalidSource)
        Button("Export JSON…", action: exportFile).disabled(editor.document == nil || editor.hasInvalidSource)
        if let url = editor.sourceURL {
            Button("Edit in Text Editor") { editor.editInTextEditor() }
            Button("Reveal in Finder") { editor.revealInFinder() }
            Button("Reload File") { request(.reload(url)) }
        }
        if let rejected = editor.rejectedURL { Button("Reload Rejected File") { request(.reload(rejected)) } }
        Button("Reload Library List", action: reloadLibrary)
        Divider()
        Button("Delete…", role: .destructive) { removeBindingOnDelete = false; deleteConfirmation = true }
            .disabled(editor.url == nil || editor.hasInvalidSource || isApplying)
    }

    func reloadLibrary() {
        model?.savedLayoutActions.reload()
        editor.refreshLibrary()
    }

    private func modeRow(_ document: SavedLayoutDocument) -> some View {
        HStack(spacing: 8) {
            LayoutModePicker("Mode", selection: Binding(get: { document.mode }, set: { request(.mode($0)) }))
                .fixedSize()
            Spacer()
            Button { editor.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!editor.canUndo)
                .help(editor.undoStack.last.map { "Undo: \($0.label)" } ?? "Nothing to undo")
                .accessibilityLabel("Undo")
            Button { editor.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!editor.canRedo)
                .help(editor.redoStack.last.map { "Redo: \($0.label)" } ?? "Nothing to redo")
                .accessibilityLabel("Redo")
            Button { showKeyboard.toggle() } label: { Image(systemName: "keyboard") }
                .popover(isPresented: $showKeyboard, arrowEdge: .bottom) { SavedLayoutKeyboardHelp() }
                .accessibilityLabel("Keyboard shortcuts")
        }
        // Undo, Redo, and Keyboard are small round icon buttons, like the page's More button.
        .buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.small)
        .font(SettingsFont.body)
        .frame(minHeight: SettingsMetrics.controlHeight + SettingsSpacing.s2)
    }

    private var sidePreferencePopover: some View {
        SavedLayoutPreferencePopover(request: preferenceRequest,
            appearance: model?.configuration.overlayAppearance ?? .init(), onDismiss: { id in
                if preferenceRequest?.id == id { preferenceRequest = nil }
            }, content: { slot, dismiss in
                AnyView(SavedLayoutPanePreferences(editor: editor, slotID: slot, groups: appGroups,
                    applications: applications, paletteSource: paletteSource, onDone: dismiss))
            })
    }

    // MARK: Side card

    /// The 200 pt card beside the canvas. Each block is one section of the group, so the group draws a
    /// hairline between blocks. Every block starts with an overline, as in the approved design.
    @ViewBuilder private func sideCard(_ document: SavedLayoutDocument) -> some View {
        SettingsGroup {
            if document.mode == .manual {
                manualCard(document)
            } else {
                let pane = selectedPane(document)
                sideSection {
                    proportionsCard(document)
                    if let pane {
                        Button("Edit preferences…") {
                            if let id = editor.preferenceSlot(in: pane) { preferenceRequest = .init(slotID: id) }
                        }.background { sidePreferencePopover }
                    }
                }
                if document.mode == .tabbed, let pane, case let .group(groupID) = pane.node {
                    sideSection {
                        SettingsOverline("Tabs")
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(SavedLayoutCanvasGeometry.slotIDs(in: pane.node, document: document), id: \.self) {
                                slotRow($0, group: groupID)
                            }
                        }
                    }
                }
                if let pane {
                    sideSection { paneActions(pane, document: document) }
                }
                sideSection {
                    SettingsRow("Pane gap") {
                        // Read the editor on every get, so the field shows the gap the layout kept.
                        SettingsNumberField("Pane gap", value: Binding(get: { editor.document?.paneGap ?? document.paneGap },
                            set: { gap in editor.edit { $0.paneGap = gap } }), in: 0...12, unit: "pt")
                    }
                    .padding(.horizontal, -SettingsMetrics.rowInset)
                    if pane == nil {
                        Button("Add Floating Window…") { floatPicker = true }
                    }
                    if let help = sideCardHelp(document) { sideHelp(help) }
                }
            }
        }
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .font(SettingsFont.body)
    }

    /// One block of the side card.
    private func sideSection<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s2) { content() }
            .padding(SettingsSpacing.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sideHelp(_ text: String) -> some View {
        Text(text).font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The hint at the bottom of an Adaptive or Tabbed side card. Nil when the selected pane is in a split.
    private func sideCardHelp(_ document: SavedLayoutDocument) -> String? {
        let inSplit = selectedPane(document).map { pane in
            guard let root = document.layout, pane.path.last != nil else { return false }
            if case .split? = SavedLayoutCanvas.node(at: Array(pane.path.dropLast()), in: root) { return true }
            return false
        } ?? false
        return inSplit ? nil : "Select a pane in a split to change its share. Or drag a divider on the canvas."
    }

    /// Split or remove the selected pane. A button that cannot run says why in its help.
    private func paneActions(_ pane: SavedLayoutPane, document: SavedLayoutDocument) -> some View {
        func reason(_ outcome: SavedLayoutOutcome) -> String? { if case let .rejected(text) = outcome { text } else { nil } }
        let columns = reason(SavedLayoutCanvas.splitting(pane.path, axis: .vertical, in: document))
        let rows = reason(SavedLayoutCanvas.splitting(pane.path, axis: .horizontal, in: document))
        let removal = reason(SavedLayoutCanvas.removingPane(pane.path, from: document))
        return VStack(alignment: .leading, spacing: SettingsSpacing.s2) {
            SettingsOverline("Pane")
            HStack(spacing: 6) {
                Button { editor.split(pane, axis: .vertical) } label: { Text("Columns") }
                    .fixedSize()
                    .disabled(columns != nil).help(columns ?? "Split this pane into columns").accessibilityLabel("Split Columns")
                Button { editor.split(pane, axis: .horizontal) } label: { Text("Rows") }
                    .fixedSize()
                    .disabled(rows != nil).help(rows ?? "Split this pane into rows").accessibilityLabel("Split Rows")
            }
            Button(role: .destructive) { editor.removePane(pane) } label: { Label("Remove Pane", systemImage: "trash") }
                .fixedSize().foregroundStyle(removal == nil ? SettingsColor.problem : SettingsColor.text3)
                .disabled(removal != nil).help(removal ?? "Remove this pane").accessibilityLabel("Remove Pane")
            Button("Add Floating Window…") { floatPicker = true }.fixedSize()
        }
    }

    private func selectedPane(_ document: SavedLayoutDocument) -> SavedLayoutPane? {
        SavedLayoutCanvasGeometry.panes(document).first { $0.id == editor.selectedPane }
    }

    /// The selected pane's share of its split: a percent field with a stepper and, for two-part splits, three presets.
    @ViewBuilder private func proportionsCard(_ document: SavedLayoutDocument) -> some View {
        SettingsOverline("Proportions")
        if let pane = selectedPane(document), let root = document.layout, let child = pane.path.last,
           case let .split(_, ratios, children)? = SavedLayoutCanvas.node(at: Array(pane.path.dropLast()), in: root) {
            let parent = Array(pane.path.dropLast())
            let share = ratios[child]
            SettingsRow("This pane", caption: children.indices.map { childName($0, in: children, document: document) }.joined(separator: "\n")) {
                SettingsNumberField("Share of this pane in percent",
                                    value: Self.shareBinding(editor: editor, parent: parent, child: child, fallback: share),
                                    in: 1...99, step: 5, unit: "%")
            }
            .padding(.horizontal, -SettingsMetrics.rowInset)
            if children.count == 2 {
                Picker("Presets", selection: Binding(get: { presetIndex(ratios) }, set: { index in
                    guard let index else { return }
                    editor.setRatio(path: parent, child: 0, ratio: [0.5, 1.0 / 3, 2.0 / 3][index])
                })) {
                    Text("Equal").tag(Optional(0))
                    Text("⅓ · ⅔").tag(Optional(1))
                    Text("⅔ · ⅓").tag(Optional(2))
                }
                .pickerStyle(.segmented).labelsHidden()
            } else {
                Button("Make Equal") {
                    if let root = editor.document?.layout, let equal = try? SavedLayoutCanvas.settingShare(
                        in: root, path: parent, child: child, to: 1 / Double(children.count)) {
                        editor.edit(label: "Make equal") { value in
                            value.layout = equal
                            if case let .split(axis, _, nodes)? = SavedLayoutCanvas.node(at: parent, in: equal) {
                                value.layout = SavedLayoutCanvas.replacing(equal, at: parent, with: .split(axis: axis,
                                    ratios: Array(repeating: 1 / Double(nodes.count), count: nodes.count), children: nodes))
                            }
                        }
                    }
                }
            }
        }
    }

    private func presetIndex(_ ratios: [Double]) -> Int? {
        [0.5, 1.0 / 3, 2.0 / 3].firstIndex { abs($0 - ratios[0]) < 0.005 }
    }

    private func childName(_ index: Int, in children: [SavedLayoutNode], document: SavedLayoutDocument) -> String {
        let ids = SavedLayoutCanvasGeometry.slotIDs(in: children[index], document: document)
        let count = SavedLayoutCanvas.leaves(children[index]).count
        if count > 1 { return "\(count) panes" }
        return ids.first.map(appName) ?? "Empty pane"
    }

    @ViewBuilder private func manualCard(_ document: SavedLayoutDocument) -> some View {
        if let id = editor.selectedRectangle, let rectangle = (document.windows + document.floats).first(where: { $0.slot == id }) {
            sideSection {
                SettingsOverline("Position and size")
                Button("Edit preferences…") { preferenceRequest = .init(slotID: id) }.background { sidePreferencePopover }
                VStack(alignment: .leading, spacing: 1) {
                    Text(appName(id)).font(SettingsFont.caption.weight(.semibold)).foregroundStyle(SettingsColor.text1).lineLimit(1)
                    Text("Percent of work area").font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
                }
                rectangleControls(rectangle)
                Menu("Move Slot To") {
                    Button("Deliberate Float") { editor.moveSlot(id, to: nil) }
                    if document.floats.contains(where: { $0.slot == id }) {
                        Button("Manual Window") { editor.returnToManualWindow(id) }
                    }
                }
                .fixedSize().accessibilityLabel("Move app slot for \(appName(id))")
                Button("Remove from Layout", role: .destructive) { editor.removeSlot(id) }.fixedSize()
                    .foregroundStyle(SettingsColor.problem)
            }
        } else {
            sideSection {
                SettingsOverline("Window")
                sideHelp("Click an app in the palette to add a window, then select its rectangle to set its position and size.")
            }
        }
    }

    // MARK: Save Current Layout

    var canCapture: Bool {
        model?.hasAccessibilityPermission == true && !isApplying && target.unavailableReason == nil
    }
    var captureHelp: String {
        "Copy the windows on \(target.name(for: target.selectionID) ?? "the selected screen")’s current desktop."
    }
    private var captureUnavailableReason: String {
        target.unavailableReason ?? (model?.hasAccessibilityPermission == true ? "Wait until Apply finishes." : "Save Current Layout needs Accessibility access.")
    }
    @ViewBuilder private func saveCurrentButton(prominent: Bool) -> some View {
        // A double click saves one layout.
        let button = Button { if !NSApp.isRepeatedClick { request(.capture) } } label: { Label("Save Current Layout", systemImage: "viewfinder") }
            .disabled(!canCapture).help(canCapture ? captureHelp : captureUnavailableReason)
        if prominent { button.buttonStyle(.borderedProminent) } else { button }
    }
    /// Captures the next picker destination, never the recovery owner's pinned display.
    private func captureDisplay() -> DisplayID? {
        refreshTarget()
        guard let id = targetOverride?.displayID ?? target.selectionID,
              model?.availableDisplays.contains(where: { $0.id == id }) == true,
              target.unavailableReason == nil else {
            editor.reportFailure(target.unavailableReason ?? "The current desktop could not be identified.")
            return nil
        }
        return id
    }
    private func saveCurrentLayout() {
        guard let model, let id = captureDisplay() else { return }
        session?.cancelReview()
        let chosen = editor.moment()
        model.withEveryWindow(of: id) { [editor] in
            let before = editor.document
            SavedLayoutQuickCapture.save(model: model, editor: editor, displayID: id, replacingDraft: editor.isUnchanged(since: chosen))
            if editor.document != before { creation.finish(); editing = false }
        } refused: { [editor] in editor.reportRefusal("save", $0) }
    }
    var updateUnavailableReason: String? {
        if isApplying { return "Wait until Apply finishes." }
        if editor.url == nil || editor.hasInvalidSource || (editor.rejectedURL != nil && editor.rejectedURL == editor.url) { return "Open a readable saved layout before updating it." }
        return canCapture ? nil : captureUnavailableReason
    }
    private func updateFileRefusal(_ url: URL) -> String? {
        guard canCapture else { return captureUnavailableReason }
        return editor.entryDocuments[url] == nil ? "Open a readable saved layout before updating it." : nil
    }
    var canUpdate: Bool { updateUnavailableReason == nil }
    private func updateFromDesktop(libraryURL: URL? = nil) {
        guard let model, let applier = model.savedLayoutApplier, let id = captureDisplay() else { return }
        let chosen = editor.moment(updating: libraryURL)
        model.withEveryWindow(of: id, named: "Update from Current Desktop") { update(from: id, applier, chosen) } refused: { [editor] in
            editor.reportRefusal("update", $0)
        }
    }
    /// - Parameter chosen: The file and the draft when the user confirmed the update.
    private func update(from id: DisplayID, _ applier: SavedLayoutApplier, _ chosen: SavedLayoutEditor.Moment) {
        do {
            let setup = try applier.captureSetup(displayID: id)
            let captured = try SavedLayoutQuickCapture.document(from: setup, existingNames: [], updating: true)
            let isSame = editor.isUnchanged(since: chosen)
            if editor.updateFromCurrentDesktop(captured, chosen: chosen, groups: applier.expandedPreferences, appName: { applier.application($0)?.name }) {
                if isSame { creation.finish(); editing = false }
                let names = Dictionary(uniqueKeysWithValues: Set(setup.windows.map(\.bundleID)).compactMap { id in
                    applier.application(id).map { (id, $0.name) }
                })
                if let leftOut = SavedLayoutQuickCapture.leftOut(of: setup, appNames: names) {
                    editor.message = [editor.message, leftOut].compactMap { $0 }.joined(separator: " ")
                }
            }
        } catch { editor.reportFailure("Couldn’t update: \(SavedLayoutQuickCapture.reason(error)) Your draft was kept.") }
    }
    var deleteSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Delete this saved layout?").font(SettingsFont.headline)
            Text("Only this library file will be deleted. Exported and imported originals will be kept.")
            if let file = editor.url?.lastPathComponent, displayTriggers?.trigger(for: file) != nil {
                Toggle("Also remove this layout’s display binding", isOn: $removeBindingOnDelete).toggleStyle(.checkbox)
            }
            HStack {
                Spacer()
                Button("Cancel") { deleteConfirmation = false }.keyboardShortcut(.cancelAction)
                Button("Delete Library File", role: .destructive) { deleteSelectedLayout(removeBinding: removeBindingOnDelete) }
            }
        }.font(SettingsFont.body).padding(24).frame(width: 430)
    }
    func deleteSelectedLayout(removeBinding: Bool = false) {
        guard !isApplying, let file = editor.url?.lastPathComponent, editor.delete() else { return }
        session?.reset(); creation.finish(); editing = false; deleteConfirmation = false
        if removeBinding, let displayTriggers, !displayTriggers.remove(file) {
            editor.reportFailure("The layout was deleted, but its display binding was kept. " + (displayTriggers.message ?? "Reload display bindings and retry."))
        }
        refreshTarget()
    }

    private var privacyDetails: some View {
        DisclosureGroup(isExpanded: $showsFileDetails) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Save Current Layout reads the current desktop. Apply arranges it and can bring windows from other desktops or open the apps of the layout. Both need Accessibility access. Editing and export work without Accessibility access.")
                Text("Window matching remembers each saved layout’s last placed positions in a separate local cache. It contains no window identities and is not exported. Delete a layout to remove its matching hints.")
                Text("Saved locally: layout name, app bundle IDs, slot and group IDs, geometry, tab order and selection, and deliberate floats. No window titles, document paths, or native desktop identities are saved.")
                Text("Files stay until you delete them. Import opens a draft and keeps the original. Export writes only to the destination you choose. Apply runs when you choose it or through Automatic Apply from a display binding you enable. Automatic Apply uses only the windows that are already on the desktop.")
                Text("Display bindings are saved separately in Display Triggers.json on this Mac: each bound display’s UUID, vendor, model, serial number, and name. They are never exported or sent anywhere. Remove a binding to delete it.")
                Text(editor.url?.path ?? "Unsaved draft — save before quitting BetterTile.")
                    .textSelection(.enabled)
            }
            .font(SettingsFont.caption).foregroundStyle(SettingsColor.text2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, SettingsMetrics.rowInset).padding(.bottom, SettingsSpacing.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            SettingsSearchTitle("File and privacy details", kind: .group)
        }
        .disclosureGroupStyle(SavedLayoutRowDisclosureStyle())
        .font(SettingsFont.body)
        .settingsGroupSurface(RoundedRectangle.settings(SettingsRadius.group))
        .settingsSearchCard("File and privacy details")
        .settingsSearchGroup("File and privacy details")
    }

    /// One tab of a Tabbed pane: which tab is selected, its order, and removal.
    private func slotRow(_ id: String, group: String) -> some View {
        HStack(spacing: 6) {
            if let value = editor.document?.groups.first(where: { $0.id == group }), let index = value.slots.firstIndex(of: id) {
                Toggle(appName(id), isOn: Binding(get: { value.selected == id }, set: { if $0 { editor.selectTab(id, group: group) } }))
                    .toggleStyle(.checkbox).lineLimit(1).truncationMode(.tail)
                    .help("Selected tab: \(tabHelp(id))").accessibilityLabel("Selected tab: \(appName(id))")
                Spacer(minLength: 0)
                Button { editor.moveTab(id, group: group, offset: -1) } label: { Image(systemName: "arrow.up") }
                    .disabled(index == 0).accessibilityLabel("Move \(appName(id)) earlier")
                Button { editor.moveTab(id, group: group, offset: 1) } label: { Image(systemName: "arrow.down") }
                    .disabled(index == value.slots.count - 1).accessibilityLabel("Move \(appName(id)) later")
                Button { editor.removeSlot(id) } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Remove \(appName(id)) from layout")
            }
        }
        .buttonStyle(.borderless).controlSize(.small)
        .frame(minHeight: SavedLayoutPageMetrics.tabRowHeight)
        // A test finds the row by the name it shows.
        .settingsFrameProbe("tab-row-" + appName(id))
    }

    private func rectangleControls(_ rectangle: SavedLayoutRectangle) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            rectangleField("X", rectangle, \.x)
            rectangleField("Y", rectangle, \.y)
            rectangleField("Width", rectangle, \.width)
            rectangleField("Height", rectangle, \.height)
        }
    }
    private func rectangleField(_ label: String, _ rectangle: SavedLayoutRectangle, _ key: WritableKeyPath<NormalizedRect, Double>) -> some View {
        SettingsRow(label, searchTitle: "Position and size") {
            SettingsNumberField("\(label) percent of work area",
                                value: Self.rectangleBinding(editor: editor, slot: rectangle.slot, key: key, fallback: rectangle.rect),
                                in: 0...100, unit: "%", fractionDigits: 2)
        }
        .padding(.horizontal, -SettingsMetrics.rowInset)
    }

    /// A pane's share of its split in percent. It reads the editor's value on every get, so after the editor
    /// rejects or adjusts a typed share the field shows the share the layout kept.
    static func shareBinding(editor: SavedLayoutEditor, parent: [Int], child: Int, fallback: Double) -> Binding<Double> {
        Binding(get: {
            guard let root = editor.document?.layout,
                  case let .split(_, ratios, _)? = SavedLayoutCanvas.node(at: parent, in: root),
                  ratios.indices.contains(child) else { return (fallback * 100).rounded() }
            return (ratios[child] * 100).rounded()
        }, set: { editor.setRatio(path: parent, child: child, ratio: $0 / 100) })
    }

    /// One edge or size of a Manual window in percent of the work area, read from the editor on every get.
    static func rectangleBinding(editor: SavedLayoutEditor, slot: String, key: WritableKeyPath<NormalizedRect, Double>,
                                 fallback: NormalizedRect) -> Binding<Double> {
        func current() -> NormalizedRect {
            guard let document = editor.document else { return fallback }
            return (document.windows + document.floats).first { $0.slot == slot }?.rect ?? fallback
        }
        return Binding(get: { current()[keyPath: key] * 100 }, set: { percent in
            var rect = current(); rect[keyPath: key] = percent / 100
            editor.setRectangle(slot, rect: rect)
        })
    }

    func appName(_ slot: String) -> String {
        Self.slotName(slot, in: editor.document, applications: knownApplications, groups: appGroups)
    }

    /// A slot's name in the side card: its first preference, named from `applications`.
    static func slotName(_ slot: String, in document: SavedLayoutDocument?, applications: [String: ApplicationChoice],
                         groups: AppGroupsDocument) -> String {
        guard let preference = document?.slots.first(where: { $0.id == slot })?.prefer.first else { return "Any window" }
        return SavedLayoutPreferencePresentation(preference, applications: applications, groups: groups).title
    }

    /// A tab row's tooltip: the app's name, and its bundle ID when no app on this Mac matches it, so two tabs
    /// of apps that are not installed stay distinguishable.
    func tabHelp(_ slot: String) -> String {
        let name = appName(slot)
        guard case let .app(id)? = editor.document?.slots.first(where: { $0.id == slot })?.prefer.first,
              knownApplications[id] == nil else { return name }
        return "\(name) · \(id)"
    }
    private func status(_ message: String, warning: Bool) -> some View {
        NoticeBanner(warning ? .warning : .info, title: message).textSelection(.enabled)
    }

    private var updateTurnsOffExtraWindows: Bool {
        let original: SavedLayoutDocument?
        if case let .updateFromFile(url) = updateAction { original = editor.entryDocuments[url] }
        else { original = editor.document }
        guard let original, let display = targetOverride?.displayID ?? target.selectionID else { return false }
        return SavedLayoutUpdateConfirmation.extraWindowsNotice(original: original, capturedMode: model?.activeMode(for: display) ?? .manual) != nil
    }

    private var updateLayoutName: String {
        if case let .updateFromFile(url) = updateAction { return editor.entryDocuments[url]?.name ?? "layout" }
        return editor.document?.name ?? "layout"
    }

    func request(_ action: SavedLayoutEditorAction) {
        switch action {
        case .updateFromDesktop:
            if let reason = updateUnavailableReason { editor.reportFailure(reason); return }
            updateAction = action; return
        case let .updateFromFile(url):
            if let reason = updateFileRefusal(url) { editor.reportFailure(reason); return }
            updateAction = action; return
        default: break
        }
        requestConfirmedUpdate(action)
    }

    func confirmUpdate() {
        guard let action = updateAction else { return }
        updateAction = nil
        requestConfirmedUpdate(action)
    }

    private func requestConfirmedUpdate(_ action: SavedLayoutEditorAction) {
        if case .updateFromDesktop = action, let reason = updateUnavailableReason { editor.reportFailure(reason); return }
        if case let .updateFromFile(url) = action, let reason = updateFileRefusal(url) { editor.reportFailure(reason); return }
        if let approved = creation.request(action, editor: editor, isApplying: isApplying) { perform(approved) }
    }
    private func confirmationText(for action: SavedLayoutEditorAction) -> String {
        switch action {
        case .mode: "Changing mode rebuilds tiled geometry. App assignments and deliberate floats are kept. Tab groups become separate windows when leaving Tabbed. The saved file stays unchanged until Save."
        case .preset: "This changes pane geometry and keeps existing panes and app assignments in order. A preset with too few panes will be rejected. The saved file stays unchanged until Save."
        case .cancelDraft: "Discarding removes this unsaved draft. Save or export it first to keep it."
        case .capture where editor.url != nil: "Discarding drops your unsaved edits and selects the capture after it is saved. The earlier saved file stays unchanged. A failed capture keeps your edits."
        default: "Continuing replaces this draft. Save or export it first to keep it. A failed import or reload keeps the last valid layout and source file."
        }
    }
    /// The layout of the last run, which started in another place or in an earlier Settings window.
    private var lastRunFile: String? { model?.savedLayoutActionFile ?? session?.owner?.fileURL?.lastPathComponent }
    /// Shows the run of `file` when the page has that layout open.
    private func adoptRun(of file: String?) -> Bool {
        guard let file, editor.url?.lastPathComponent == file, let document = editor.document else { return false }
        return session?.adoptRun(document: document) == true
    }
    /// The first layout of a new page keeps its last run. After that, a run of this page ends when
    /// the user opens another layout or edits this one. An Apply that still runs goes on, without a warning.
    func resetApplyGroup(isFirstLayout: Bool = false) {
        guard !adoptRun(of: isFirstLayout ? lastRunFile : model?.savedLayoutActionFile) else { return }
        if model?.savedLayoutActionFile != nil { session?.cancelReview() }
        else if !isApplying { session?.reset() }
    }

    func perform(_ action: SavedLayoutEditorAction) {
        guard !isApplying || action.allowedDuringApply else { return }
        if case .updateFromDesktop = action, let reason = updateUnavailableReason { editor.reportFailure(reason); return }
        if case let .updateFromFile(url) = action, let reason = updateFileRefusal(url) { editor.reportFailure(reason); return }
        resetApplyGroup()
        switch action {
        case let .new(setup): if creation.begin(setup, editor: editor) { editing = true }
        case .capture: saveCurrentLayout()
        case .updateFromDesktop: updateFromDesktop()
        case let .updateFromFile(url):
            updateFromDesktop(libraryURL: url)
        case .cancelDraft:
            if creation.cancel(editor: editor) { editing = false }
        case let .open(url, applying):
            guard editor.load(url) else { return }
            creation.finish(); editing = false
            if applying, let document = editor.document { apply(document) }
        case let .reload(url): editor.reload(url)
        case let .importFile(url): if editor.beginImport(url, groups: model?.appGroupsStore) { creation.finish() }
        case let .mode(mode): editor.setMode(mode)
        case let .preset(preset): editor.setPreset(preset)
        }
    }
    private func showName(_ action: NameAction) {
        proposedName = (editor.document?.name ?? "Untitled Layout") + (action == .saveAs && editor.url != nil ? " Copy" : "")
        nameAction = action
    }
    private func nameSheet(_ action: NameAction) -> some View {
        let title = action == .saveAs && editor.url != nil ? "Duplicate" : action.rawValue
        return VStack(alignment: .leading, spacing: 14) {
            Text(title + " Layout").font(SettingsFont.headline)
            TextField("Layout name", text: $proposedName).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Layout name").focused($nameFocused).onAppear { nameFocused = true }
            Text(action == .saveAs ? "Create a new local file. Existing files stay unchanged." :
                (editor.url == nil ? "The new name stays in your draft until you Save." : "Save this layout with the new name."))
                .font(SettingsFont.body).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { nameAction = nil }.keyboardShortcut(.cancelAction)
                Button(title) {
                    let succeeded: Bool
                    if action == .saveAs {
                        succeeded = editor.save(as: proposedName)
                    } else {
                        succeeded = editor.edit { $0.name = proposedName } && (editor.url == nil || editor.save())
                    }
                    if succeeded {
                        nameAction = nil
                        if action == .saveAs, creation.isDraft { creation.finish(); editing = false }
                    }
                }.keyboardShortcut(.defaultAction).disabled(proposedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            editorMessageNotice
        }.font(SettingsFont.body).padding(20).frame(width: 420).interactiveDismissDisabled()
    }
    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false; panel.message = "Import one desktop layout. The original file will not be changed."
        if panel.runModal() == .OK, let url = panel.url { request(.importFile(url)) }
    }
    private func exportFile() { showingExport = true }
    private func chooseExportDestination() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "layout.json"
        panel.message = "The export includes this layout and copies of the App Groups it uses."
        if panel.runModal() == .OK, let url = panel.url { editor.export(to: url, groups: appGroups) }
    }
}

struct SavedLayoutApplicationSheet: View {
    var makePicker: (Set<String>, @escaping (ApplicationChoice) -> Void) -> ApplicationPicker = {
        ApplicationPicker(exclusions: $0, onChoose: $1)
    }
    let title: String
    let onChoose: (ApplicationChoice) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Text("Choose an app for this layout. This does not launch or move it.").font(.callout).foregroundStyle(PopupGlass.secondaryText)
            makePicker([], onChoose)
            HStack { Spacer(); Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction) }
        }.padding(20).frame(width: 430, height: 480)
    }
}

/// Tracks the page's containing window without retaining it in SwiftUI state.
struct SavedLayoutTargetWindowObserver: NSViewRepresentable {
    var onBecameKey: () -> Void

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.onBecameKey = onBecameKey }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.stopObserving() }

    final class Anchor: NSView {
        var onBecameKey: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(becameKey),
                name: NSWindow.didBecomeKeyNotification, object: window)
        }
        @objc private func becameKey(_ notification: Notification) { onBecameKey?() }
        func stopObserving() {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
            onBecameKey = nil
        }
    }
}

/// Retains section selection and pending edits across page value refreshes.
@Observable @MainActor final class SavedLayoutAppGroupsIntegration {
    var section: AppGroupsSectionModel?
}

// MARK: - Saved Layouts styles

/// Saved Layouts measurements on the shared Settings tokens.
enum SavedLayoutPageMetrics {
    /// The space between the page's sections.
    static let sectionSpacing: CGFloat = 22
    /// A layout card: a 16:10 picture over the name and Apply.
    static let cardMinWidth: CGFloat = 178
    static let cardMaxWidth: CGFloat = 234
    /// The room for Apply beside the second line of a card.
    static let cardApplyHeight: CGFloat = 20
    static let cardApplyWidth: CGFloat = 54
    /// The Find a layout field, for a library that needs it.
    static let searchWidth: CGFloat = 190
    static let searchMinimum = 6
    /// The layout preview beside the plan lines.
    static let previewWidth: CGFloat = 250
    static let previewGap: CGFloat = 14
    /// A tab row in the side card.
    static let tabRowHeight: CGFloat = 30
    /// The first-use tiles.
    static let firstUseGap: CGFloat = 6
    static let firstUseTilePadding: CGFloat = 14
}

extension View {
    /// A text field drawn as a capsule well, with a leading magnifying glass for a search field.
    func savedLayoutWell(search: Bool = false) -> some View {
        textFieldStyle(.plain)
            .font(SettingsFont.control)
            .padding(.leading, search ? 26 : 10).padding(.trailing, 10)
            .frame(height: SettingsMetrics.controlHeight)
            .background(SettingsColor.well, in: Capsule())
            .overlay(alignment: .leading) {
                if search {
                    Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(SettingsColor.text2)
                        .padding(.leading, 10)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .overlay(Capsule().strokeBorder(SettingsColor.controlBorder, lineWidth: 0.5))
    }
}

/// A section that opens and closes: a chevron and a group-title label, with the content below it.
struct SavedLayoutSectionDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: SettingsSpacing.s3) {
            SavedLayoutDisclosureButton(isExpanded: configuration.$isExpanded) {
                configuration.label.font(SettingsFont.headline).foregroundStyle(SettingsColor.text1)
            }
            .padding(.horizontal, SettingsMetrics.groupEdgeInset)
            if configuration.isExpanded { configuration.content }
        }
    }
}

/// A disclosure row inside a group: the row title with a chevron, and the content under it.
struct SavedLayoutRowDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SavedLayoutDisclosureButton(isExpanded: configuration.$isExpanded) {
                configuration.label.font(SettingsFont.body).foregroundStyle(SettingsColor.text1)
            }
            .padding(.horizontal, SettingsMetrics.rowInset)
            .frame(minHeight: SettingsMetrics.rowMinHeight)
            if configuration.isExpanded { configuration.content }
        }
    }
}

/// The chevron and label that open and close a disclosure.
private struct SavedLayoutDisclosureButton<Label: View>: View {
    @Binding var isExpanded: Bool
    @ViewBuilder let label: Label

    var body: some View {
        Button { withAnimation(.snappy(duration: 0.15)) { isExpanded.toggle() } } label: {
            HStack(spacing: SettingsSpacing.s2) {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(SettingsColor.text2)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 12)
                    .accessibilityHidden(true)
                label
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isExpanded ? [.isButton, .isSelected] : .isButton)
    }
}

/// The preview stage under the Saved Layouts preview and canvas: a painted sky-and-land picture in light
/// appearance and a dusk picture in dark appearance (`SettingsStageBackdrop`, shared with Try a divider's
/// stage). It is drawn, never read from the user's desktop picture. Windows on it are frosted panes with a
/// light rim.
enum SavedLayoutStage {
    /// The stage corner radius: a stage inside a group uses the tile radius.
    static let radius = SettingsRadius.tile
    /// A pane or window on the editor canvas, 4 pt inside the stage: 12 - 4 = 8.
    static let paneRadius = SettingsRadius.thumbnail
    /// A window or pane on the stage.
    static let window = dynamic(light: NSColor(white: 1, alpha: 0.6), dark: NSColor(white: 1, alpha: 0.17))
    static let windowRim = dynamic(light: NSColor(white: 1, alpha: 0.96), dark: NSColor(white: 1, alpha: 0.48))
    /// An empty pane: a faint fill with a light rim.
    static let emptyWindow = Color.white.opacity(0.08)
    static let emptyRim = Color.white.opacity(0.55)
    /// The base of a small chip on the stage, such as a plan badge.
    static let chip = dynamic(light: NSColor(white: 1, alpha: 0.82), dark: NSColor(srgbRed: 28 / 255, green: 32 / 255, blue: 38 / 255, alpha: 0.78))
    /// Text on a stage window.
    static let ink = dynamic(light: NSColor(white: 0, alpha: 0.8), dark: .white)
    static let secondaryInk = dynamic(light: NSColor(white: 0, alpha: 0.6), dark: NSColor(white: 1, alpha: 0.76))

    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }
}
