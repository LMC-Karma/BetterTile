// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileMacOS

/// Where a command was chosen, and what it was chosen for.
struct CommandTarget {
    /// Nil for the right-click menus, which also hold commands of their own.
    var surface: AppCommandSurface?
    /// The display of a Desktop Bar or a menu. Nil means the pointer's
    /// display for a desktop, and the display in use for everything else.
    var display: DisplayID?
    /// The window and desktop that the open wheel captured.
    var wheel: LayoutWheelTarget?
    /// What a menu showed when it opened. A later change refuses the choice.
    var desktop: SavedLayoutDesktop?
    var setupRevision: Int?
    /// The display in use when a surface opened, so that drawing it reads no
    /// window again. Nil means that each check reads it.
    var inUse: DisplayInUse?

    struct DisplayInUse: Equatable {
        /// For the modes, and for Save Current Layout, which needs a window that BetterTile can place.
        var mode: DisplayID?, saving: DisplayID?
    }

    /// The display of the window, mode and Saved Layout commands. Nil means the display in use.
    /// A surface that names its display gets these commands there, also when another one is in use.
    var workDisplay: DisplayID? { wheel?.displayID ?? display }

    static let panel = CommandTarget(surface: .panel)
    static let shortcut = CommandTarget(surface: .shortcut)
    static let menu = CommandTarget()
    static func wheel(_ target: LayoutWheelTarget) -> Self { .init(surface: .wheel, wheel: target) }
    static func desktopBar(_ display: DisplayID) -> Self { .init(surface: .desktopBar, display: display) }

    /// The keys that chose the command can still be down.
    fileprivate var usesKeys: Bool { surface == .wheel || surface == .shortcut }
}

enum CommandAvailability: Equatable {
    case available
    case unavailable(String)

    var reason: String? { if case let .unavailable(reason) = self { reason } else { nil } }
}

/// Runs every command of the catalog, from every surface, and says why one
/// cannot run. It only forwards: the model and the workspace runtime own the work.
@MainActor final class CommandCenter {
    private unowned let model: BetterTileModel
    private var runtime: WorkspaceRuntime? { model.workspaceRuntime }

    var keysAreUp: () -> Bool = {
        NSEvent.modifierFlags.isDisjoint(with: [.control, .shift, .option, .command, .function])
            // 57 is Caps Lock, which stays down while it is on.
            && !(0..<127).contains { $0 != 57 && CGEventSource.keyState(.combinedSessionState, key: $0) }
    }
    /// The Layout Wheel keeps a middle click from other apps, so ask the hardware too.
    var mouseButtonsAreUp: () -> Bool = {
        NSEvent.pressedMouseButtons == 0 && !(0..<8).contains {
            CGMouseButton(rawValue: $0).map { CGEventSource.buttonState(.hidSystemState, button: $0) } == true
        }
    }
    /// Nothing that chose a command from the wheel or a shortcut is still down.
    var inputIsUp: Bool { keysAreUp() && mouseButtonsAreUp() }
    /// A menu keeps its caller until it closes. Only the wheel opens one here,
    /// and its event handler must return first.
    var presentMenu: (NSMenu) -> Void = { menu in
        nonisolated(unsafe) let menu = menu
        RunLoop.main.perform { MainActor.assumeIsolated { _ = menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) } }
    }

    /// Opens a menu under the button that asked for it.
    var presentMenuBelow: (NSMenu, NSView) -> Void = { menu, view in
        _ = menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 5 : -5), in: view)
    }

    /// Runs work once the menu tracks the pointer, so a slow app cannot keep
    /// the menu from opening.
    var whenMenuIsOpen: (@escaping @MainActor @Sendable () -> Void) -> Void = { work in
        RunLoop.main.perform(inModes: [.eventTracking]) { MainActor.assumeIsolated(work) }
    }

    init(model: BetterTileModel) { self.model = model }

    // MARK: Description

    /// The title with the user's own names.
    func title(_ command: AppCommand) -> String {
        switch command {
        case let .savedLayout(file): model.savedLayoutActions.name(of: file) ?? command.title
        case let .workspace(id): runtime?.workspaceEntry(id)?.name ?? command.title
        default: command.title
        }
    }

    /// The title in a menu, where three dots mean that a window opens.
    func menuTitle(_ command: AppCommand, desktop: SavedLayoutDesktop? = nil) -> String {
        switch command {
        case .action(.windowSwitcher), .action(.addDesktop): title(command) + "…"
        case .action(.nameDesktop):
            desktop.flatMap { runtime?.bindings.entry(for: $0) } == nil ? "Name This Desktop…" : "Edit Workspace…"
        case .action(.openSettings): "Settings…"
        default: title(command)
        }
    }

    /// The state of a switch or a mode. Nil for a command without one.
    func isOn(_ command: AppCommand, _ target: CommandTarget) -> Bool? {
        let configuration = model.configuration
        switch command {
        case let .mode(mode):
            let display = target.wheel?.displayID ?? modeDisplay(target) ?? (target.inUse.map(\.mode) ?? model.modeCommandDisplayID)
            return mode == (display.flatMap(model.activeMode) ?? configuration.defaultLayoutMode)
        case let .toggle(value):
            switch value {
            case .dragSnapping: return configuration.snappingEnabled
            case .linkedResize: return configuration.linkedResizeEnabled
            case .windowPreviews: return model.windowPreviews.requested
            case .halo: return configuration.activeFocusHalo != .off
            case .border: return configuration.focusEffects.isEnabled && configuration.focusEffects.border != .off
            case .dimming: return configuration.focusEffects.isEnabled && configuration.focusEffects.dimming != .off
            case .glide: return model.effectiveWindowMotion == .spring
            case .desktopBar: return runtime?.switching.dock == true
            case .desktopBarFold: return runtime?.switching.barFolded == true
            }
        default: return nil
        }
    }

    // MARK: Availability

    /// Why the command waits for a feature that the user turned off. The
    /// commands that turn a feature on have no such reason. Undo Apply has none
    /// either, because an earlier Apply can still be undone.
    func offReason(_ command: AppCommand) -> String? {
        switch command {
        case .savedLayout, .action(.savedLayoutsMenu), .action(.saveCurrentLayout), .action(.stopFollowing):
            model.savedLayoutsEnabled ? nil : BetterTileModel.savedLayoutsOff
        case .action(.nextPreset):
            model.configuration.layoutWheel.isEnabled ? nil : BetterTileModel.layoutWheelOff
        case .action(.windowSwitcher):
            // A user who never had a shortcut can still open the list with the command.
            runtime?.switcherIsTurnedOff == true ? WorkspaceRuntime.switcherOff : nil
        default: nil
        }
    }

    private static let noRuntime = "Desktop Workspaces are not available."
    static let needsAccess = "Needs Accessibility access"

    /// A quick check that a surface can make while it is open. It reads no
    /// other desktop: `reachability(_:_:)` answers that after the surface shows.
    func availability(_ command: AppCommand, _ target: CommandTarget) -> CommandAvailability {
        (target.surface.flatMap(command.exclusion) ?? problem(command, target)).map(CommandAvailability.unavailable) ?? .available
    }

    private func problem(_ command: AppCommand, _ target: CommandTarget) -> String? {
        if case .unknown = command { return AppCommand.unknownReason }
        if let reason = offReason(command) { return reason }
        if let wheel = target.wheel, let known = knownToTheWheel(command) {
            if case let .unavailable(reason) = model.previewLayoutWheel(known, for: wheel) { return reason }
            return nil
        }
        switch command {
        case let .window(action):
            guard model.hasAccessibilityPermission else { return Self.needsAccess }
            if action == .showTabBar { return model.showTabBarProblem(on: target.display) }
            return action.isTabCommand ? model.tabCommandProblem : nil
        case .mode, .action(.repairLayout): return model.hasAccessibilityPermission ? model.arrangeProblem : Self.needsAccess
        case .preset, .action(.chooseLayout): return model.chooseLayoutProblem(on: target.workDisplay)
        case let .savedLayout(file): return model.savedLayoutProblem(file)
        case .action(.undoApply): return model.undoApplyProblem(on: target.wheel?.displayID)
        case .action(.stopFollowing): return model.followedSavedLayout(on: target.workDisplay) == nil ? "This desktop does not follow a Saved Layout." : nil
        case .action(.saveCurrentLayout): return model.saveCurrentLayoutProblem(on: target.workDisplay, inUse: target.inUse)
        case .action(.savedLayoutsMenu), .action(.openSettings), .unknown: return nil
        case .action(.nextPreset):
            if let problem = model.commandSettingsProblem { return problem }
            guard model.configuration.layoutWheel.isEnabled else { return "Layout Wheel is off." }
            return model.commandSettings.settings.presets.count > 1 ? nil : "There is only one Layout Wheel preset."
        case let .toggle(value):
            switch value {
            case .desktopBar: return runtime.map { $0.desktopBarProblem } ?? Self.noRuntime
            case .desktopBarFold: return runtime.map { $0.barFoldProblem } ?? Self.noRuntime
            default: return nil
            }
        case .desktop, .workspace, .action(.nextDesktop), .action(.previousDesktop), .action(.desktopsMenu), .action(.addDesktop),
             .action(.nameDesktop), .action(.saveSetup), .action(.restoreSetup), .action(.windowSwitcher):
            guard let runtime else { return Self.noRuntime }
            // The right-click menus keep the conditions they always had.
            guard target.surface == nil || model.hasAccessibilityPermission else { return Self.needsAccess }
            return runtime.problem(command, on: display(target), menu: target.surface == nil)
        }
    }

    /// Whether a desktop command can arrive. It visits nothing and changes
    /// nothing, but it reads the windows of every desktop, so call it after
    /// the surface is visible. Dim a command only for `no`.
    func reachability(_ command: AppCommand, _ target: CommandTarget, in reading: WorkspaceObservation? = nil) -> DesktopReach {
        guard let runtime, let display = display(target) else { return .unknown }
        return runtime.reach(command, on: display, in: reading)
    }

    // MARK: Perform

    func perform(_ command: AppCommand, _ target: CommandTarget) {
        // The wheel's own path checks its captured target again and reports.
        if let wheel = target.wheel, let known = knownToTheWheel(command) {
            model.performLayoutWheel(known, for: wheel)
            return
        }
        // A press during travel stops it. It must not wait for a check. After
        // an interruption only the wheel and shortcuts can be part of that press.
        if isTravel(command), let runtime, target.usesKeys ? runtime.isTravelling : runtime.isVisiting {
            cancelTravel()
            runtime.stopTravel()
            return
        }
        if [.action(.undoApply), .action(.stopFollowing)].contains(command) { model.refreshSavedLayoutActionTarget() }
        // Held keys can add presses, so the desktop is checked when it starts.
        // A window action reports its own reason, with the window it read.
        let checksLater = switch command {
        case .window: target.surface != .desktopBar
        default: isTravel(command) && target.usesKeys
        }
        if !checksLater, let reason = availability(command, target).reason {
            refuse(command, reason, target)
            return
        }
        switch command {
        case let .window(action): model.perform(action, halo: target.surface == .shortcut ? .keyboardShortcut : .command)
        case let .mode(mode):
            if let display = modeDisplay(target) { model.setActiveMode(mode, on: display) } else { model.setActiveMode(mode) }
        case let .preset(preset): model.performTabbed(.preset(preset, grouping: .keepTabGroups))
        case let .toggle(value): toggle(value, target)
        case let .savedLayout(file): model.applySavedLayoutReportingRefusal(file, display: target.workDisplay)
        case .desktop, .workspace: travel(.to(command), target)
        case .unknown: break
        case let .action(action):
            switch action {
            case .repairLayout: model.repairCurrentLayout()
            case .chooseLayout: model.showLayoutGallery(on: target.workDisplay)
            case .undoApply: model.undoApply(on: target.wheel?.displayID)
            case .stopFollowing:
                model.stopFollowingSavedLayout(on: target.workDisplay)
                confirm("Stopped following the Saved Layout", target)
            case .saveCurrentLayout: model.saveCurrentLayout(on: target.workDisplay)
            case .savedLayoutsMenu: presentMenu(savedLayoutsMenu(target))
            case .desktopsMenu: presentMenu(desktopsMenu(target))
            case .nextDesktop: travel(.steps(1), target)
            case .previousDesktop: travel(.steps(-1), target)
            case .addDesktop:
                let display = target.display ?? (target.usesKeys ? display(target) : nil)
                openDialog(command, target) { $0.addDesktop(display: display) }
            case .nameDesktop: runtime?.nameDesktop(target.desktop, on: display(target))
            case .saveSetup, .restoreSetup:
                openDialog(command, target) {
                    $0.startSetup(saving: action == .saveSetup, revision: target.setupRevision, asking: target.usesKeys)
                }
            case .windowSwitcher: runtime?.beginPicker()
            case .nextPreset:
                guard model.activateNextWheelPreset() else {
                    refuse(command, model.statusMessage ?? "Try again.", target)
                    return
                }
                confirm("Layout Wheel: " + model.commandSettings.settings.active.name, target)
            case .openSettings: model.openSettings()
            }
        }
    }

    /// A dialog keeps its caller until it closes. A shortcut and the wheel run
    /// on the main queue, which would then wait too. The run loop starts the
    /// dialog instead, so a second press arrives at once and is refused.
    private func openDialog(_ command: AppCommand, _ target: CommandTarget, _ open: @escaping @MainActor (WorkspaceRuntime) -> Void) {
        guard target.usesKeys else {
            if let runtime { open(runtime) }
            return
        }
        let start: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, let runtime else { return }
            // Two presses can wait here together.
            if let reason = availability(command, target).reason { refuse(command, reason, target) } else { open(runtime) }
        }
        RunLoop.main.perform { MainActor.assumeIsolated(start) }
    }

    /// The form that the wheel had before the catalog. It keeps the captured
    /// window, the preview and every result text.
    private func knownToTheWheel(_ command: AppCommand) -> LayoutWheelCommand? {
        let known = LayoutWheelCommand(command)
        if case .app = known { return nil }
        return known
    }

    /// The display of the desktop commands. A wheel without a window opened
    /// for one desktop, so it keeps that display when the pointer leaves it.
    private func display(_ target: CommandTarget) -> DisplayID? {
        if let named = target.display ?? target.desktop?.displayID { return named }
        if let wheel = target.wheel, wheel.windowID == nil { return wheel.displayID }
        return target.surface == nil ? nil : runtime?.displayUnderPointer()
    }

    /// Nil means the display in use, for the check and for the command.
    private func modeDisplay(_ target: CommandTarget) -> DisplayID? { target.display ?? target.desktop?.displayID }

    /// A menu shows the new state itself the next time it opens.
    private func confirm(_ message: String, _ target: CommandTarget) {
        guard target.surface != nil else { return }
        model.presentActionResult(succeeded: true, successMessage: message, displayID: target.wheel?.displayID ?? display(target))
    }

    /// Says that nothing happened, and why.
    func refuse(_ command: AppCommand, _ reason: String, _ target: CommandTarget) {
        model.statusMessage = reason
        model.presentActionResult(succeeded: false, feedback: .failure(title: title(command) + " is not available", detail: reason),
                                  displayID: target.wheel?.displayID ?? display(target))
    }

    // MARK: Switches

    /// What a switch turns on again. The user's strength lasts until BetterTile quits.
    private var lastHalo = FocusHaloMode.afterActions
    private var lastBorder = FocusBorderWidth.medium
    private var lastDimming = FocusDimming.medium

    private func toggle(_ value: AppCommand.Switch, _ target: CommandTarget) {
        let wasOn = isOn(.toggle(value), target) == true
        switch value {
        case .dragSnapping: model.updateConfiguration { $0.snappingEnabled = !wasOn }
        case .linkedResize: model.updateConfiguration { $0.linkedResizeEnabled = !wasOn }
        case .halo, .border, .dimming:
            let current = model.configuration
            if current.focusHalo != .off { lastHalo = current.focusHalo }
            if current.focusEffects.border != .off { lastBorder = current.focusEffects.border }
            if current.focusEffects.dimming != .off { lastDimming = current.focusEffects.dimming }
            model.updateConfiguration {
                if !wasOn, !$0.focusEffects.isEnabled {
                    // The main switch would also turn on the other stored effects.
                    $0.focusHalo = .off
                    $0.focusEffects.border = .off
                    $0.focusEffects.dimming = .off
                    $0.focusEffects.isEnabled = true
                }
                switch value {
                case .halo: $0.focusHalo = wasOn ? .off : lastHalo
                case .border: $0.focusEffects.border = wasOn ? .off : lastBorder
                default: $0.focusEffects.dimming = wasOn ? .off : lastDimming
                }
            }
        // Turning these on needs the explanation and consent in Settings.
        case .windowPreviews:
            guard wasOn else { return openSettings(.windowPreviews, row: "Screen Recording") }
            model.windowPreviews.disable()
        case .glide:
            guard wasOn else { return openSettings(.windowLayout, row: WindowMotionText.title) }
            model.setWindowMotion(.instant)
        case .desktopBar: runtime?.setDesktopBarEnabled(!wasOn)
        case .desktopBarFold:
            runtime?.setBarFolded(!wasOn)
            return
        }
        guard isOn(.toggle(value), target) == !wasOn else {
            refuse(.toggle(value), runtime?.takeBarProblem() ?? model.statusMessage ?? "Try again.", target)
            return
        }
        let name = value == .desktopBar ? "Desktop Bar" : value.title
        confirm(name + (wasOn ? " off" : " on"), target)
    }

    private func openSettings(_ page: SettingsDestination, row: String? = nil) {
        model.requestedSettingsRow = row.map { .init(page: page, kind: .setting, title: $0) }
        model.requestedSettingsDestination = page
        model.openSettings()
    }

    // MARK: Travel

    private enum Move { case steps(Int), to(AppCommand) }
    private var pending: (move: Move, target: CommandTarget)?
    private(set) var travelWait: Task<Void, Never>?
    static let releaseLimit = Duration.seconds(2)

    private func isTravel(_ command: AppCommand) -> Bool {
        switch command {
        case .desktop, .workspace, .action(.nextDesktop), .action(.previousDesktop): true
        default: false
        }
    }

    private func cancelTravel() {
        travelWait?.cancel()
        travelWait = nil
        pending = nil
    }

    /// The input check needs every key up. Presses until then add up to one
    /// move.
    private func travel(_ move: Move, _ target: CommandTarget) {
        // A workspace knows its display. The others were refused without one.
        var target = target
        target.display = display(target)
        let display = target.display
        guard target.usesKeys else { start(move, target); return }
        var next = move
        if case let .steps(more) = move, let pending, pending.target.display == display, case let .steps(steps) = pending.move {
            next = .steps(steps + more)
        }
        travelWait?.cancel()
        pending = (next, target)
        let clock = model.clock, deadline = clock.now + Self.releaseLimit
        travelWait = Task { @MainActor [weak self] in
            while let self, !inputIsUp {
                guard clock.now < deadline else {
                    cancelTravel()
                    let held = keysAreUp() ? "mouse button" : "keys"
                    model.statusMessage = "Release the \(held) to switch desktops."
                    model.presentActionResult(succeeded: false, feedback: .failure(title: "Couldn’t switch desktops",
                        detail: "Release the \(held), then try again."), displayID: display)
                    return
                }
                try? await clock.sleep(for: .milliseconds(20))
                if Task.isCancelled { return }
            }
            guard let self, !Task.isCancelled, let (move, target) = pending else { return }
            (travelWait, pending) = (nil, nil)
            start(move, target)
        }
    }

    private func start(_ move: Move, _ target: CommandTarget) {
        guard let runtime else { return }
        let command: AppCommand
        switch move {
        case .steps(0): return
        case let .steps(steps): command = .action(steps > 0 ? .nextDesktop : .previousDesktop)
        case let .to(value): command = value
        }
        if let reason = availability(command, target).reason {
            refuse(command, reason, target)
            return
        }
        func visit() {
            switch move {
            case let .steps(steps): if let display = target.display { runtime.step(by: steps, on: display) }
            case let .to(.desktop(number)): if let display = target.display { runtime.visitDesktop(number: number, on: display) }
            case let .to(.workspace(id)): runtime.openWorkspace(id)
            case .to: break
            }
        }
        if target.usesKeys { runtime.startFromKeys(visit) } else { visit() }
    }

    // MARK: Menus

    /// One command as a menu item. The title, the check and the enabled state
    /// come from the catalog; the reason shows only where the menu has room.
    func menuItem(_ command: AppCommand, _ target: CommandTarget, showsReason: Bool = false,
                  willPerform: @escaping () -> Void = {}) -> NSMenuItem {
        let item = WorkspaceMenuItem(title: menuTitle(command, desktop: target.desktop)) { [weak self] in
            willPerform()
            self?.perform(command, target)
        }
        item.showIcon(command.menuImage(panes: model.savedLayoutPanes(command)))
        let availability = availability(command, target)
        item.isEnabled = availability == .available
        item.state = isOn(command, target) == true ? .on : .off
        if showsReason { item.subtitle = availability.reason }
        return item
    }

    private func menu(_ title: String, _ items: [NSMenuItem?]) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        for item in items { menu.addItem(item ?? .separator()) }
        return menu
    }

    func savedLayoutsMenu(_ target: CommandTarget) -> NSMenu {
        func items(_ entries: [SavedLayoutActionEntry]) -> [NSMenuItem] {
            entries.map { menuItem(.savedLayout(file: $0.file), target, showsReason: true) }
        }
        // As in Grouped, "Show in the Layout Wheel" puts a layout in reach.
        let shown = model.savedLayoutActions.wheelEntries, files = Set(shown.map(\.file))
        let others = model.savedLayoutActions.entries.filter { !files.contains($0.file) }
        var layouts = items(shown.isEmpty ? others : shown)
        if !shown.isEmpty, !others.isEmpty {
            let more = NSMenuItem(title: "Other Saved Layouts", action: nil, keyEquivalent: "")
            more.showIcon(AppCommand.action(.savedLayoutsMenu).menuImage())
            more.submenu = menu(more.title, items(others))
            layouts.append(more)
        }
        return menu("Saved Layouts", layouts + (layouts.isEmpty ? [] : [nil]) + [
            menuItem(.action(.saveCurrentLayout), target, showsReason: true),
            WorkspaceMenuItem(title: "Open Saved Layouts Settings…", symbol: AppCommand.action(.openSettings).symbolName) { [weak self] in self?.openSettings(.savedLayouts) },
        ])
    }

    /// `willPerform` lets the menu bar panel close before the desktop changes.
    func desktopsMenu(_ target: CommandTarget, willPerform: @escaping () -> Void = {}) -> NSMenu {
        var items: [NSMenuItem?] = []
        // The pointer can leave the display while the menu is open.
        var target = target
        target.display = display(target)
        if let runtime, let display = target.display {
            var others: [(command: AppCommand, item: NSMenuItem)] = []
            for (command, name, isCurrent) in runtime.desktopCommands(on: display) {
                let item = menuItem(command, target, willPerform: willPerform)
                item.title = name
                item.state = isCurrent ? .on : .off
                if item.isEnabled { others.append((command, item)) }
                items.append(item)
            }
            // One read of the windows answers for every desktop.
            if !others.isEmpty {
                whenMenuIsOpen { [weak self, target, others] in
                    guard let self, let reading = model.observeWorkspace() else { return }
                    for (command, item) in others {
                        guard case let .no(reason) = reachability(command, target, in: reading) else { continue }
                        item.isEnabled = false
                        item.subtitle = reason
                    }
                }
            }
            items += items.isEmpty ? [] : [nil]
        }
        items += [.addDesktop, .nameDesktop].map { menuItem(.action($0), target, showsReason: true, willPerform: willPerform) }
        items += [nil] + [.saveSetup, .restoreSetup].map { menuItem(.action($0), target, showsReason: true, willPerform: willPerform) }
        return menu("Desktops", items)
    }

    func presetsMenu(_ target: CommandTarget) -> NSMenu {
        let settings = model.commandSettings.settings
        return menu("Layout Wheel", settings.presets.map { preset in
            let item = WorkspaceMenuItem(title: preset.name) { [weak self] in
                guard let self, !model.activateWheelPreset(preset.id) else { return }
                refuse(.action(.nextPreset), model.statusMessage ?? "Try again.", target)
            }
            item.state = preset.id == settings.activePreset ? .on : .off
            item.showIcon(LayoutWheelPicture(model.wheelContents(preset)).menuImage())
            return item
        })
    }
}
