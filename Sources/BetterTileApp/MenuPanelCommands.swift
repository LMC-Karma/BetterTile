// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI

/// What the menu bar panel knows about the desktops while it is open. It opens
/// with the desktop order alone. Whether a desktop can be reached takes a read
/// of every window, so that waits until the panel is on screen and the user rests.
@MainActor @Observable final class MenuPanelDesktops {
    /// The desktops that the row shows, or nil when macOS did not report them.
    struct Row: Equatable {
        var name: String
        var number: Int
        var count: Int

        /// For the preview in Settings.
        static let sample = Row(name: "Desktop 2", number: 2, count: 3)
    }

    private(set) var row: Row?
    /// Why a desktop command cannot run. Only a known reason dims a control.
    private(set) var problems: [AppCommand: String] = [:]
    /// The display that the panel opened on. The pointer can leave it.
    private(set) var display: DisplayID?
    /// The row had a place in this opening. The place stays when the row goes,
    /// so that no other control moves under the pointer.
    private(set) var keepsSpace = false
    /// Read once for all tiles, and only for the tiles that need it.
    private(set) var inUse: CommandTarget.DisplayInUse?
    @ObservationIgnored private unowned let model: BetterTileModel
    @ObservationIgnored private var order: DesktopNavigation?
    @ObservationIgnored private var isShown = false
    /// Each opening has its own number. Nil while the panel is closed.
    @ObservationIgnored private var opening: Int?
    @ObservationIgnored private var openings = 0
    @ObservationIgnored private(set) var check: Task<Void, Never>?

    /// The pointer and the keys rest, so a short pause of the main thread delays no click.
    @ObservationIgnored var isIdle: () -> Bool = {
        guard NSEvent.pressedMouseButtons == 0, let any = CGEventType(rawValue: ~0) else { return false }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any) > 0.2
    }

    init(model: BetterTileModel) { self.model = model }

    /// Before the panel shows. It reads no list of windows and no files.
    func willOpen() {
        didClose()
        openings += 1
        opening = openings
        read(on: model.workspaceRuntime?.displayUnderPointer())
        set(\.keepsSpace, row != nil || (model.hasAccessibilityPermission && isChanging))
        model.workspaceRuntime?.bindingsDidChange = { [weak self, openings] in
            Task { @MainActor in self?.refresh(in: openings) }
        }
        follow()
    }

    /// After the panel shows.
    func didOpen() {
        guard opening != nil else { return }
        isShown = true
        startCheck()
    }

    func didClose() {
        (opening, isShown) = (nil, false)
        check?.cancel()
        model.workspaceRuntime?.bindingsDidChange = nil
    }

    /// macOS reports no desktop that is added or removed elsewhere. This finds
    /// it before the user can click the row.
    func pointerEntered() {
        guard let opening, let display, !isChanging, model.desktopOrder(on: display) != order else { return }
        refresh(in: opening)
    }

    // MARK: A change while the panel is open

    private var isChanging: Bool {
        model.isStabilizingSpace || model.isHoldingDisplayChange || !model.hasAccessibilityPermission
    }

    private func follow() {
        guard let opening else { return }
        withObservationTracking { _ = isChanging } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.opening == opening else { return }
                self.follow()
                self.refresh(in: opening)
            }
        }
    }

    /// While the desktop changes, the row keeps what it shows.
    private func refresh(in opening: Int) {
        guard self.opening == opening, !isChanging else { return }
        read(on: display ?? model.workspaceRuntime?.displayUnderPointer())
        if row != nil { set(\.keepsSpace, true) }
        if isShown { startCheck() }
    }

    /// Each write draws the tiles again, so an equal value is not written.
    private func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<MenuPanelDesktops, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    private func read(on display: DisplayID?) {
        check?.cancel()
        let runtime = model.workspaceRuntime
        set(\.display, display)
        set(\.inUse, model.panelCommands.contains(where: Self.usesDisplayInUse) ? model.displayInUse() : nil)
        order = display.flatMap(model.desktopOrder)
        var found: [AppCommand: String] = [:], next: Row?
        if let display, let runtime, let order, let index = order.order.firstIndex(of: order.current) {
            next = .init(name: runtime.desktopName(order.current, number: index + 1, on: display), number: index + 1, count: order.order.count)
            for command in shown { found[command] = WorkspaceRuntime.problem(command, in: order) }
        }
        set(\.row, next)
        set(\.problems, found)
    }

    // MARK: The check for the windows

    private var shown: Set<AppCommand> {
        Set([.action(.previousDesktop), .action(.nextDesktop)] + model.panelCommands.filter(Self.dependsOnDesktop))
    }

    /// One read of the windows answers for every desktop. Each desktop then has
    /// its own short turn, so that a click never waits for all of them.
    /// Just after a desktop change nothing is certain, so only the order counts.
    private func startCheck() {
        check?.cancel()
        guard row != nil, let runtime = model.workspaceRuntime, runtime.canCheckDesktops else { return }
        let generation = model.workspaceGeneration, clock = model.clock, target = target
        check = Task { @MainActor [weak self] in
            while let self, !isIdle() {
                try? await clock.sleep(for: .milliseconds(50))
                if Task.isCancelled { return }
            }
            // A visit or a password field can start while this waits. Its reason would stay on the arrows.
            guard let self, !Task.isCancelled, model.isWorkspaceCurrent(generation), runtime.canCheckDesktops else { return }
            var next = problems, open: [AppCommand] = []
            for command in shown where next[command] == nil {
                if let reason = model.commands.availability(command, target).reason { next[command] = reason } else { open.append(command) }
            }
            // With a desktop shortcut of macOS only the visit itself can tell.
            if !open.isEmpty, !runtime.switching.desktopShortcuts, let reading = model.observeWorkspace() {
                for command in open {
                    try? await clock.sleep(for: .milliseconds(10))
                    guard !Task.isCancelled, model.isWorkspaceCurrent(generation), runtime.canCheckDesktops else { return }
                    if case let .no(reason) = model.commands.reachability(command, target, in: reading) { next[command] = reason }
                }
            }
            set(\.problems, next)
        }
    }

    var target: CommandTarget { .init(surface: .panel, display: display) }

    /// These depend on the live desktops.
    static func dependsOnDesktop(_ command: AppCommand) -> Bool {
        switch command {
        case .desktop, .workspace, .action(.nextDesktop), .action(.previousDesktop), .action(.nameDesktop): true
        default: false
        }
    }

    private static func usesDisplayInUse(_ command: AppCommand) -> Bool {
        switch command {
        case .mode, .action(.saveCurrentLayout): true
        default: false
        }
    }
}

/// The current desktop with its neighbors and the list of all of them, then the
/// preset of the Layout Wheel when the wheel is on and there is a choice. Neither takes space unused.
/// Without `desktops` it is a sample that does nothing.
struct MenuPanelRows: View {
    @Bindable var model: BetterTileModel
    let desktops: MenuPanelDesktops?
    let close: () -> Void

    private var presets: [LayoutWheelPreset] { model.commandSettings.settings.presets }

    var body: some View {
        Group {
            if let row = desktops == nil ? .sample : desktops?.row {
                HStack(spacing: MenuPanelMetrics.gap) {
                    step(.action(.previousDesktop))
                    MenuPanelMenuButton(row: .desktops, title: row.name,
                                        detail: "\(row.number) of \(row.count)", help: "Desktops") { anchor in
                        guard let desktops else { return }
                        let menu = model.commands.desktopsMenu(desktops.target, willPerform: close)
                        model.commands.presentMenuBelow(menu, anchor)
                    }
                    step(.action(.nextDesktop))
                }
                .onHover { if $0 { desktops?.pointerEntered() } }
            } else if desktops?.keepsSpace == true {
                Color.clear.frame(height: MenuPanelMenuButton.height)
            }
            if presets.count > 1, model.configuration.layoutWheel.isEnabled {
                MenuPanelMenuButton(row: .wheelPreset, title: model.commandSettings.settings.active.name,
                                    detail: "Layout Wheel", help: "Layout Wheel preset") { anchor in
                    guard desktops != nil else { return }
                    model.commands.presentMenuBelow(model.commands.presetsMenu(.panel), anchor)
                }
                .disabled(desktops != nil && model.commandSettingsProblem != nil)
            }
        }
        .allowsHitTesting(desktops != nil)
        .accessibilityHidden(desktops == nil)
    }

    private func step(_ command: AppCommand) -> some View {
        let problem = desktops?.problems[command]
        return Button {
            guard let desktops else { return }
            close()
            model.commands.perform(command, desktops.target)
        } label: {
            Image(systemName: command.symbolName)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 34, height: MenuPanelMenuButton.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(ActionTileButtonStyle())
        .disabled(problem != nil)
        .accessibilityLabel(command.title)
        .help(problem ?? command.title)
    }
}

/// A row of the panel that opens a native menu below itself.
struct MenuPanelMenuButton: View {
    static let height: CGFloat = 32
    let row: MenuPanelRow
    let title: String
    let detail: String
    let help: String
    let open: (NSView) -> Void
    @State private var anchor = NSView()

    var body: some View {
        Button { open(anchor) } label: {
            HStack(spacing: MenuPanelLabelStyle.spacing) {
                row.icon.font(.system(size: MenuPanelLabelStyle.symbolSize)).frame(width: MenuPanelLabelStyle.iconWidth)
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(detail).font(.system(size: 11)).fixedSize()
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .padding(.horizontal, MenuPanelLabelStyle.inset)
            .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height)
            .background(MenuAnchor(view: anchor))
            .contentShape(Rectangle())
        }
        .buttonStyle(ActionTileButtonStyle())
        .accessibilityLabel(help)
        .accessibilityValue("\(title), \(detail)")
        .help(help)
    }

    struct MenuAnchor: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }
}

/// The tiles of the panel, in the user's order.
struct MenuPanelCommandGrid: View {
    @Bindable var model: BetterTileModel
    let desktops: MenuPanelDesktops
    let close: () -> Void

    var body: some View {
        LazyVGrid(columns: MenuPanelMetrics.columns, spacing: MenuPanelMetrics.gap) {
            ForEach(model.panelCommands) { command in
                let problem = problem(command)
                MenuPanelActionButton(command: command, title: model.commands.title(command), shortcut: model.shortcut(for: command),
                                      panes: model.savedLayoutPanes(command),
                                      isOn: model.commands.isOn(command, target(command)), isEnabled: problem == nil, problem: problem) {
                    if !Self.staysOpen(after: command) { close() }
                    // The display in use at the click counts, not the one that the tile was drawn with.
                    var now = target(command)
                    now.inUse = nil
                    model.commands.perform(command, now)
                }
            }
        }
    }

    /// A switch and the next preset show their new state in the panel. A
    /// switch that needs consent opens Settings, which closes the panel.
    static func staysOpen(after command: AppCommand) -> Bool {
        switch command {
        case .toggle, .action(.nextPreset): true
        default: false
        }
    }

    /// Everything but a desktop works on the display in use.
    private func target(_ command: AppCommand) -> CommandTarget {
        command.group == .desktops ? desktops.target : .init(surface: .panel, inUse: desktops.inUse)
    }

    private func problem(_ command: AppCommand) -> String? {
        // A window action explains itself when it runs, with the window it read.
        if case .window = command { return model.hasAccessibilityPermission ? nil : CommandCenter.needsAccess }
        if MenuPanelDesktops.dependsOnDesktop(command) {
            return model.hasAccessibilityPermission ? desktops.problems[command] : CommandCenter.needsAccess
        }
        return model.commands.availability(command, target(command)).reason
    }
}
