// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

#if DEBUG
import AppKit
import BetterTileCore
import SwiftUI

/// Two synthetic desktops. No configuration store, Accessibility requests or native window writes.
struct WorkspacePreview {
    enum Desktop: String, CaseIterable {
        case drafting = "Drafting"
        case research = "Research"

        var space: NativeSpaceID { .init(rawValue: self == .drafting ? 1 : 2) }
        var file: String { rawValue + ".json" }

        var layout: SavedLayoutDocument {
            switch self {
            case .drafting:
                SavedLayoutDocument(name: "Notes & Safari", mode: .bento,
                    layout: .split(axis: .vertical, ratios: [0.65, 0.35], children: [.slot("notes"), .slot("web")]),
                    slots: [.init(id: "notes", bundleID: "com.apple.Notes"), .init(id: "web", bundleID: "com.apple.Safari")])
            case .research:
                SavedLayoutDocument(name: "Safari & Preview Tabs", mode: .tabbed, layout: .group("tabs"),
                    slots: [.init(id: "web", bundleID: "com.apple.Safari"), .init(id: "pdf", bundleID: "com.apple.Preview")],
                    groups: [.init(id: "tabs", slots: ["web", "pdf"], selected: "pdf")])
            }
        }
    }

    static let display = DisplayID(rawValue: "preview")
    static let area = BTRect(x: 0, y: 0, width: 1440, height: 900)
    struct Desk: Equatable {
        var windows: [WindowSnapshot]
        var session: SavedLayoutSession = .manual

        var eligible: [SavedLayoutEligibleWindow] {
            windows.compactMap { window -> SavedLayoutEligibleWindow? in
                guard let bundle = window.bundleIdentifier else { return nil }
                return .init(id: window.id, bundleID: bundle, frame: window.frame)
            }
        }

        mutating func apply(_ layout: SavedLayoutDocument) throws {
            let plan = try SavedLayoutPlanner.plan(layout, in: WorkspacePreview.area, windows: eligible, currentSession: session)
            install(plan)
        }

        mutating func install(_ plan: SavedLayoutApplyPlan) {
            for placement in plan.placements {
                if let index = windows.firstIndex(where: { $0.id == placement.windowID }) {
                    windows[index].frame = placement.frame
                }
            }
            session = plan.targetSession
        }

        mutating func reveal(_ id: WindowID) {
            if case var .tabbed(tabs) = session {
                tabs.select(id)
                session = .tabbed(tabs)
            }
        }
    }

    private(set) var current = Desktop.drafting
    private(set) var catalog = WorkspaceCatalog()
    private var ids: [Desktop: WorkspaceID] = [:]
    private static let library = Set(Desktop.allCases.map(\.file))

    var defaultFile: String? {
        catalog.entries.first { $0.id == ids[current] }?.defaultLayoutFile
    }

    mutating func setDefault(_ file: String?) {
        guard var entry = catalog.entries.first(where: { $0.id == ids[current] }),
              entry.setDefaultLayoutFile(file, in: Self.library) else { return }
        catalog.set(entry)
    }
    private(set) var desks: [Desktop: Desk]
    // Saved Layout Undo belongs to a display. A visit hides the checkpoint until its owner returns.
    private var checkpoint: (owner: Desktop, previous: Desk)?
    var previous: Desk? { checkpoint?.owner == current ? checkpoint?.previous : nil }
    private(set) var recent: [WindowID]
    private var sequence = 4
    private var revision: UInt64 = 0
    private var sessions = LayoutSessionStore()
    var windows: [WindowSnapshot] { Desktop.allCases.flatMap { desks[$0]?.windows ?? [] } }

    init() throws {
        func window(_ id: String, _ pid: Int32, _ app: String, _ title: String, _ x: Double, _ width: Double) -> WindowSnapshot {
            .init(id: .init(rawValue: id), processIdentifier: pid, bundleIdentifier: "com.apple." + app, title: title,
                  frame: BTRect(x: x, y: 0, width: width, height: 900), displayID: Self.display)
        }
        let notes = window("1:1:1", 1, "Notes", "Chapter one", 0, 792)
        let references = window("2:1:2", 2, "Safari", "References", 798, 642)
        let fieldGuide = window("2:1:3", 2, "Safari", "Field guide", 0, 720)
        let paper = window("3:1:4", 3, "Preview", "Research paper", 720, 720)
        var research = Desk(windows: [fieldGuide, paper])
        try research.apply(Desktop.research.layout)
        desks = [.drafting: Desk(windows: [notes, references]), .research: research]
        recent = [notes.id, fieldGuide.id, references.id, paper.id]
        for desktop in Desktop.allCases {
            var entry = WorkspaceCatalog.Entry(name: desktop.rawValue, remindAtSignIn: desktop == .drafting)
            entry.setDefaultLayoutFile(desktop.file, in: Self.library)
            catalog.set(entry)
            ids[desktop] = entry.id
        }
        synchronize(.research)
        synchronize(.drafting)
    }

    private mutating func synchronize(_ desktop: Desktop) {
        guard let desk = desks[desktop] else { return }
        sessions.select(displayID: Self.display, nativeSpaceID: desktop.space, defaultMode: desk.session.mode)
        sessions.update(Self.display) { session in
            session.mode = desk.session.mode
            session.windowIDs = Set(desk.windows.map(\.id))
            if case let .tabbed(tabs) = desk.session { session.tabbedState = tabs }
            else { session.tabbedState = nil }
        }
        revision += 1
    }

    var inventory: WindowInventory {
        let byID = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
        let spaces = Set(Desktop.allCases.map(\.space))
        let desktop = NativeDesktopObservation(
            currentSpaceByDisplay: [Self.display: current.space], knownSpacesByDisplay: [Self.display: spaces],
            windowMembership: byID.compactMapValues { window in owner(of: window.id).map { [$0.space] } })
        return WindowInventory(revision: revision, verifiedWindows: recent.compactMap { byID[$0] },
                               visibleWindowIDs: Set(visible.map(\.id)), desktop: desktop, sessions: sessions)
    }

    var switcherRows: [WindowSwitcherRow] {
        inventory.rows.map { row in
            let app = row.bundleIdentifier?.split(separator: ".").last.map(String.init) ?? "Window"
            return WindowSwitcherRow(id: row.id, appName: app, title: row.title,
                                     workspaceLabel: owner(of: row.id)?.rawValue ?? "")
        }
    }

    var focusedID: WindowID? {
        let shown = Set(visible.map(\.id))
        return recent.first(where: shown.contains)
    }

    func owner(of id: WindowID) -> Desktop? {
        Desktop.allCases.first { desks[$0]?.windows.contains(where: { $0.id == id }) == true }
    }

    mutating func visit(_ desktop: Desktop) {
        guard desktop != current else { return }
        current = desktop
        synchronize(current)
    }

    mutating func applyDefault() throws {
        guard let defaultFile else { return }
        try apply(file: defaultFile)
    }

    mutating func apply(file: String) throws {
        guard let layout = Desktop.allCases.first(where: { $0.file == file })?.layout,
              let original = desks[current] else { return }
        var desk = original
        try desk.apply(layout)
        guard desk != original else { return }
        checkpoint = (current, original)
        desks[current] = desk
        synchronize(current)
    }

    mutating func undo() {
        guard let previous else { return }
        desks[current] = previous
        synchronize(current)
        checkpoint = nil
    }

    /// Simulate the same apps creating new windows in a different order, without using old IDs as evidence.
    mutating func reopen() throws {
        guard let old = desks[current] else { return }
        let roles = Dictionary(uniqueKeysWithValues: old.eligible.map { ($0.id, $0.bundleID) })
        let frames = Dictionary(uniqueKeysWithValues: old.windows.map { ($0.id, $0.frame) })
        var recovery = try WorkspaceContinuityRecovery(capturing: .init(
            session: old.session, bundleIDs: roles, frames: frames, workArea: Self.area))
        var returned = Desk(windows: old.windows.reversed().map { window in
            sequence += 1
            var copy = window
            copy.id = WindowID(rawValue: "\(copy.processIdentifier):1:\(sequence)")
            copy.frame = Self.area
            return copy
        })
        let result = try recovery.recover(in: Self.area, windows: returned.eligible)
        guard let plan = result.plan, result.pendingSlots.isEmpty else { throw PreviewError.unmatched }
        returned.install(plan)
        desks[current] = returned
        checkpoint = nil
        recent.removeAll { frames[$0] != nil }
        recent.insert(contentsOf: returned.windows.map(\.id), at: 0)
        synchronize(current)
    }

    enum PreviewError: LocalizedError {
        case unmatched
        var errorDescription: String? { "The sample windows could not be matched." }
    }

    mutating func focus(_ id: WindowID) {
        let original = inventory
        revision += 1
        let checked = inventory
        var decision = original.resolve(id, in: checked)
        if case let .visitAndRecheck(display, space) = decision {
            guard display == Self.display, let destination = Desktop.allCases.first(where: { $0.space == space }) else { return }
            visit(destination)
            decision = checked.resolve(id, in: inventory, afterVisit: true)
        }
        switch decision {
        case .focus: break
        case .selectTab:
            desks[current]?.reveal(id)
            synchronize(current)
        case .manual, .cancel, .visitAndRecheck: return
        }
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
    }

    var visible: [WindowSnapshot] {
        guard let desk = desks[current] else { return [] }
        guard case let .tabbed(tabs) = desk.session else { return desk.windows }
        return desk.windows.filter { tabs.selectedWindowIDs.contains($0.id) }
    }
}

@MainActor final class WorkspacePreviewDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let view = WorkspacePreviewView(model: try WorkspacePreview())
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "BetterTile Debug — Workspace Preview"
            window.styleMask = [.titled, .closable, .resizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        } catch {
            NSApp.presentError(error)
            NSApp.terminate(nil)
        }
    }

    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }
}

private struct PreviewSwitcher: View {
    @State private var session: WindowSwitcherSession

    init(rows: [WindowSwitcherRow], focused: WindowID?, finish: @escaping (WindowID?) -> Void) {
        let session = WindowSwitcherSession(rows: rows, focusedID: focused, onFinish: finish)
        session.beginBrowsing()
        _session = State(initialValue: session)
    }

    var body: some View {
        WindowSwitcherView(session: session)
            .frame(width: 420, height: 300)
            .onDisappear { session.cancel() }
    }
}

private struct WorkspacePreviewView: View {
    @State var model: WorkspacePreview
    @State private var problem: String?
    @State private var showSwitcher = false
    @State private var dock = DockCompanionInteraction<String>.drawer

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Desktop Workspaces").font(.title2.bold())
                Button("Switch Windows", systemImage: "macwindow.and.cursorarrow") {
                    showSwitcher = true
                }
                .keyboardShortcut("k", modifiers: .command)
                .popover(isPresented: $showSwitcher) {
                    PreviewSwitcher(rows: model.switcherRows, focused: model.focusedID) { id in
                        showSwitcher = false
                        if let id { model.focus(id) }
                    }
                }
                Spacer()
                Picker("Workspace", selection: Binding(get: { model.current }, set: { model.visit($0) })) {
                    ForEach(WorkspacePreview.Desktop.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    desktop
                    HStack {
                        Picker("Default layout", selection: Binding(
                            get: { model.defaultFile }, set: { model.setDefault($0) }
                        )) {
                            Text("None").tag(nil as String?)
                            ForEach(WorkspacePreview.Desktop.allCases, id: \.self) {
                                Text($0.layout.name).tag(Optional($0.file))
                            }
                        }
                        Spacer()
                        if model.previous != nil { Button("Undo Apply") { model.undo() } }
                        Button("Apply Default") {
                            do { try model.applyDefault(); problem = nil }
                            catch { problem = error.localizedDescription }
                        }.disabled(model.defaultFile == nil)
                    }
                    if let problem { Text(problem).foregroundStyle(.red) }
                }
                companion.frame(width: 368)
            }
            HStack {
                Text("Sample windows only. Your desktops and Saved Layouts stay unchanged.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Simulate Reopen") {
                    do { try model.reopen(); problem = nil }
                    catch { problem = error.localizedDescription }
                }
            }
        }
        .padding(24)
        .frame(minWidth: 920, idealWidth: 1040, minHeight: 520, idealHeight: 620)
    }

    // Simulate an adjacent control and an app icon, without observing or covering the real Dock.
    private var companion: some View {
        VStack(spacing: 8) {
            switch dock {
            case .drawer:
                DockCompanionDrawer(
                    windows: drawerRows(app: nil),
                    workspaces: WorkspacePreview.Desktop.allCases.map { desktop in
                        .init(id: desktop.rawValue, title: desktop.rawValue) {
                            model.visit(desktop)
                            dock = .closed
                        }
                    },
                    savedLayouts: WorkspacePreview.Desktop.allCases.map { template in
                        .init(id: template.file, title: template.layout.name) {
                            do { try model.apply(file: template.file); problem = nil }
                            catch { problem = error.localizedDescription }
                            dock = .closed
                        }
                    }, focus: choose)
                    .workspaceGlass()
            case let .preview(app, _):
                Spacer()
                let windows = drawerRows(app: app)
                let display = DisplaySnapshot(id: WorkspacePreview.display, frame: WorkspacePreview.area,
                                              visibleFrame: WorkspacePreview.area, scaleFactor: 2)
                let dockFrame = BTRect(x: 320, y: 828, width: 800, height: 72)
                if let area = DockPreviewArea(dock: dockFrame, display: display),
                   let layout = DockWindowPreviewLayout(in: area, anchor: dockFrame.center,
                                                       windowCount: windows.count, pictures: false) {
                    DockWindowPreview(layout: layout, windows: windows, thumbnails: nil, focus: choose)
                        .workspaceGlass()
                        .onHover { dock.hover($0 ? app : nil, at: .now) }
                }
            case .closed, .dwelling:
                Spacer()
                Text("Hover over Safari or open the workspace drawer.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                Spacer()
            }
            HStack {
                Label("Safari", systemImage: "safari")
                    .padding(10).workspaceGlass(radius: 20)
                    .onHover { dock.hover($0 ? "Safari" : nil, at: .now) }
                    .accessibilityAction { dock = .preview("Safari") }
                Button("Workspaces", systemImage: "rectangle.3.group") { dock.clickCompanion() }
                    .buttonStyle(.bordered).controlSize(.large)
            }
        }
        .task(id: dock.deadline) {
            guard let deadline = dock.deadline else { return }
            do { try await Task.sleep(until: deadline, clock: .continuous) }
            catch { return }
            guard dock.deadline == deadline else { return }
            dock.advance(to: .now)
        }
    }

    private func drawerRows(app: String?) -> [DockCompanionDrawer.Window] {
        model.switcherRows.filter { app == nil || $0.appName == app }.map { row in
            .init(id: row.id, appName: row.appName, title: row.title, workspace: row.workspaceLabel)
        }
    }

    private func choose(_ id: WindowID) {
        dock = .closed
        model.focus(id)
    }

    private var desktop: some View {
        GeometryReader { proxy in
            let scaleX = proxy.size.width / WorkspacePreview.area.size.width
            let scaleY = proxy.size.height / WorkspacePreview.area.size.height
            ForEach(model.visible, id: \.id) { window in
                VStack(spacing: 8) {
                    Image(systemName: symbol(for: window)).font(.largeTitle).accessibilityHidden(true)
                    Text(window.title).font(.headline)
                }
                .foregroundStyle(.white)
                .frame(width: max(0, window.frame.size.width * scaleX - 4),
                       height: max(0, window.frame.size.height * scaleY - 4))
                .background(.black.opacity(0.36), in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    if model.focusedID == window.id {
                        RoundedRectangle(cornerRadius: 12).strokeBorder(.white, lineWidth: 2)
                    }
                }
                .position(x: window.frame.midX * scaleX, y: window.frame.midY * scaleY)
            }
        }
        .padding(10)
        .background(LinearGradient(colors: [.indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 18))
    }

    private func symbol(for window: WindowSnapshot) -> String {
        switch window.bundleIdentifier {
        case "com.apple.Safari": "safari"
        case "com.apple.Notes": "note.text"
        default: "doc.richtext"
        }
    }
}
#endif
