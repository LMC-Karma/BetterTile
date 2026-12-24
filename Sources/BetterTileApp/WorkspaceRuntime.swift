// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import Carbon.HIToolbox
import BetterTileCore
import BetterTileMacOS
import SwiftUI

/// One immutable set of labels, IDs and icons per presentation. A row never calls AX.
@MainActor struct WorkspaceRows {
    let source: WorkspaceObservation
    var rows: [WindowSwitcherRow] = []
    var icons: [WindowID: NSImage] = [:]

    init(_ source: WorkspaceObservation, bindings: WorkspaceBindings, app: String? = nil,
         members: [WindowInventory.Row]? = nil, localOnly: Bool = false, loadMetadata: Bool = true,
         lookup: (Int32) -> (String?, NSImage?) = { pid in
             let application = RunningApplicationLookup.application(processIdentifier: pid)
             return (application?.localizedName, application?.icon)
         }, displayName: (DisplayID) -> String? = { _ in nil }) {
        self.source = source
        var applications: [Int32: (String?, NSImage?)] = [:]
        var orders: [DisplayID: [NativeSpaceID]] = [:]
        var untitledVisits: [Int32: Int] = [:]
        for row in members ?? source.inventory.rows {
            guard !row.isMinimized, !row.isFullScreen, !row.isHidden,
                  row.location != .unknown, (!localOnly || row.location == .visible),
                  app == nil || app == row.bundleIdentifier else { continue }
            let metadata = loadMetadata ? (applications[row.processIdentifier] ?? lookup(row.processIdentifier)) : (nil, nil)
            if loadMetadata { applications[row.processIdentifier] = metadata }
            icons[row.id] = metadata.1
            let name = metadata.0 ?? row.bundleIdentifier?.split(separator: ".").last.map(String.init) ?? "App"
            let desktop = row.spaces.count == 1 ? row.spaces.first.map {
                SavedLayoutDesktop(displayID: row.displayID, spaceID: $0)
            } : nil
            let workspace = desktop.flatMap { bindings.entry(for: $0)?.name }
            var destination: WindowDestination?
            if loadMetadata, row.location == .remote, let desktop, let observation = source.desktop {
                if orders[row.displayID] == nil {
                    orders[row.displayID] = DesktopNavigation(observation, display: row.displayID)?.order ?? []
                }
                let name = workspace ?? orders[row.displayID]?.firstIndex(of: desktop.spaceID)
                    .map { "Desktop \($0 + 1)" } ?? "Other desktop"
                let display = observation.currentSpaceByDisplay.count > 1 ? displayName(row.displayID) : nil
                destination = WindowDestination(desktop: name, display: display.flatMap { $0.isEmpty ? nil : $0 })
            }
            var title = row.title
            if row.requiresVisit && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                untitledVisits[row.processIdentifier, default: 0] += 1
                title = "Window \(untitledVisits[row.processIdentifier, default: 0])"
            }
            rows.append(.init(id: row.id, appName: name, title: title,
                              workspaceLabel: destination?.label ?? workspace ?? "", destination: destination,
                              canCloseOrMinimize: row.canCloseOrMinimize))
        }
    }

    var drawer: [DockCompanionDrawer.Window] {
        rows.map { row in
            .init(id: row.id, appName: row.appName, title: row.title, workspace: row.workspaceLabel, destination: row.destination,
                  icon: icons[row.id].map { Image(nsImage: $0) }, canCloseOrMinimize: row.canCloseOrMinimize)
        }
    }
}

@MainActor final class WorkspaceRuntime: NSObject, NSMenuDelegate {
    enum Trigger: String, CaseIterable { case off = "Off", option = "Option-Tab", command = "Replace Command-Tab" }
    let model: BetterTileModel
    var displayName: @MainActor (DisplayID) -> String? = DisplayFingerprintReader.currentName(for:)
    let panels: WorkspacePanels
    var bindings = WorkspaceBindings()
    private var interruptedBindings: WorkspaceBindings?
    let switching = SwitchingPreferences()
    private(set) var trigger: Trigger {
        get { switching.activeTrigger }
        set { switching.activeTrigger = newValue }
    }
    private var memories: [WorkspaceID: WorkspaceContinuityRecovery] = [:]
    private let store: WorkspaceStore?
    private let defaults: UserDefaults?
    private(set) var keepsWorkspaces = false
    private static let keepKey = "BetterTileKeepWorkspaces"
    private static let dockKey = "BetterTileDockCompanion"
    private static let shortcutKey = "BetterTileSwitcherShortcut"
    private static let switcherStyleKey = "BetterTileWindowSwitcherStyle"
    private static let switcherSizeKey = "BetterTileWindowSwitcherSize"
    private static let previewSizeKey = "BetterTileDockPreviewSize"
    private static let previewStyleKey = "BetterTileDockPreviewStyle"
    private static let matchDockKey = "BetterTileMatchDockSize"
    private static let barSizeKey = "BetterTileDesktopBarSize"
    private static let barFinishKey = "BetterTileDesktopBarFinish"
    private var option: WindowSwitcherShortcut?
    private var command: CommandTabShortcut?
    var makeCommandShortcut = CommandTabShortcut.init(onEvent:)
    private var thumbnails: WindowThumbnails?
    private var picker: WindowSwitcherSession?
    private var pickerDelay: Task<Void, Never>?
    private var presentHeldPicker: (() -> Void)?
    private var reservations: [WorkspaceID: WorkspaceReservation] = [:]
    private var automatic: Set<WorkspaceID> = []
    private var tracking: [WorkspaceID: Set<WindowID>] = [:]
    private var changedWindows: Set<WindowID> = []
    private var lastGeometryChange = ContinuousClock.now
    private var captureTask: Task<Void, Never>?
    private var loginTask: Task<Void, Never>?
    private var handledLogin = false
    private var navigation: Task<Void, Never>?
    private var visit: Task<Void, Never>?
    private var opening: Task<Void, Never>?
    private static let includeRemoteKey = "BetterTileSwitcherOtherDesktops"
    private var gesture = false
    private var suspended = false
    private var dockTask: Task<Void, Never>?
    private let observer = DockCompanionObserver()
    private enum HoverTarget: Equatable, Sendable {
        case application(String)
        case desktop(NativeSpaceID)
    }
    private var interaction = DockCompanionInteraction<HoverTarget>.closed
    private var bar: DesktopBarSnapshot?
    private var barAppearance: OverlayAppearance?
    private var barDisplay: DisplaySnapshot?
    private static let styleKey = "BetterTileDesktopBarStyle"
    private static let hoverKey = "BetterTileDesktopBarHover"
    private static let previewAxisKey = "BetterTileDockPreviewAxis"
    var barStyle: DesktopBarStyle { switching.style }
    var hoverApps: Bool { switching.hoverApps }
    private var placement: DockCompanionPlacement?
    private var drawerFrame: BTRect?
    private var emptyDockApp: String?
    private var drawerGrid = false
    /// A list/grid toggle is still the same presentation. No second AX sweep.
    private(set) var drawerRows: WorkspaceRows?
    private var lastPointer: NSPoint?
    private var dockSchedule = DockProbeSchedule()
    private var lastDock: BTRect?

    init(model: BetterTileModel, defaults: UserDefaults? = nil, store: WorkspaceStore? = nil,
         panels: WorkspacePanels = WorkspacePanels()) {
        self.model = model
        self.panels = panels
        self.defaults = defaults
        self.store = store
        if let value = defaults?.string(forKey: Self.styleKey), let style = DesktopBarStyle(rawValue: value) {
            switching.style = style
        }
        switching.previewAxis = defaults?.string(forKey: Self.previewAxisKey)
            .flatMap(DockWindowPreviewLayout.Axis.init(rawValue:)) ?? .horizontal
        switching.hoverApps = defaults?.object(forKey: Self.hoverKey) as? Bool ?? true
        switching.dock = defaults?.bool(forKey: Self.dockKey) == true
        switching.remote = defaults?.object(forKey: Self.includeRemoteKey) as? Bool ?? true
        switching.shortcut = defaults?.string(forKey: Self.shortcutKey).flatMap(Trigger.init(rawValue:)) ?? .off
        switching.switcherStyle = defaults?.string(forKey: Self.switcherStyleKey)
            .flatMap(WindowSwitcherStyle.init(rawValue:)) ?? .grid
        func size(_ key: String) -> SwitchingSize {
            defaults?.string(forKey: key).flatMap(SwitchingSize.init(rawValue:)) ?? .medium
        }
        switching.switcherSize = size(Self.switcherSizeKey)
        switching.previewSize = size(Self.previewSizeKey)
        switching.previewStyle = defaults?.string(forKey: Self.previewStyleKey)
            .flatMap(DockWindowPreviewLayout.Style.init(rawValue:)) ?? .regular
        switching.matchDockSize = defaults?.object(forKey: Self.matchDockKey) as? Bool ?? true
        switching.barSize = size(Self.barSizeKey)
        switching.barFinish = defaults?.string(forKey: Self.barFinishKey)
            .flatMap(DesktopBarFinish.init(rawValue:)) ?? .clear
        super.init()
        if defaults?.bool(forKey: Self.keepKey) == true, let store {
            let records = store.load()
            keepsWorkspaces = true
            var entries: [WorkspaceCatalog.Entry] = []
            for record in records {
                let id = WorkspaceID(rawValue: record.id)
                var entry = WorkspaceCatalog.Entry(id: id, name: record.name, remindAtSignIn: record.remindAtSignIn)
                if let file = record.defaultLayoutFile { entry.setDefaultLayoutFile(file, in: [file]) }
                entries.append(entry)
                reservations[id] = record.reservation
                if record.followsChanges == true { automatic.insert(id) }
                if let document = record.checkpoint { memories[id] = try? .init(restoring: document) }
            }
            bindings = WorkspaceBindings(entries: entries)
        }
        model.windowPreviews.invalidate = { [weak self] in self?.thumbnails?.close() }
        model.workspaceShortcutChanged = { [weak self] in
            guard let self, trigger != .off else { return }
            // Applying a layout or changing Spaces only pauses new chords.
            // A shortcut recording or a binding conflict releases the reservation.
            if self.model.isShortcutCaptureActive || shortcutConflict(trigger) { disableShortcuts() }
        }
        model.workspaceRuntime = self
        model.workspaceGeometryChanged = { [weak self] in self?.scheduleCapture(for: $0) }
        model.workspaceResumed = { [weak self] in self?.resumePreferences() }
        model.workspaceInterrupted = { [weak self] stop in
            guard let self else { return }
            if stop { self.stop(preservingDesktops: self.model.hasAccessibilityPermission) }
            else { self.cancel() }
        }
    }

    func finishBeforeQuit() {
        if !changedWindows.isEmpty { captureSettledChanges() }
        stop()
    }

    func stop(preservingDesktops: Bool = false) {
        loginTask?.cancel()
        navigation?.cancel()
        visit?.cancel()
        visit = nil
        cancel()
        disableShortcuts()
        dockTask?.cancel()
        dockTask = nil
        // A lock and sleep can arrive together. Keep the first pairing out of
        // reach of all commands until the settled display list confirms it.
        if preservingDesktops {
            if interruptedBindings == nil, bindings.catalog.entries.contains(where: { bindings.desktop(for: $0.id) != nil }) {
                interruptedBindings = bindings
            }
        } else {
            interruptedBindings = nil
            tracking.removeAll()
        }
        bindings.reconcile(nil)
    }

    func resumePreferences() {
        guard model.workspaceAvailable else { return }
        if var previous = interruptedBindings {
            interruptedBindings = nil
            if previous.catalog.entries == bindings.catalog.entries {
                previous.reconcile(model.desktopBarTopology(displays: model.workspaceDisplays()))
                bindings = previous
            }
            tracking = tracking.filter { bindings.desktop(for: $0.key) != nil }
        }
        if dockTask == nil, switching.dock { toggleDock() }
        if trigger == .off, switching.shortcut != .off, !shortcutConflict(switching.shortcut) {
            selectTrigger(switching.shortcut, interactive: false)
        }
    }

    @discardableResult func saveWorkspaces() -> Bool {
        guard keepsWorkspaces, let store else { return true }
        let records = bindings.catalog.entries.map { entry in
            WorkspaceStore.Record(id: entry.id.rawValue, name: entry.name, defaultLayoutFile: entry.defaultLayoutFile,
                                  remindAtSignIn: entry.remindAtSignIn, checkpoint: memories[entry.id]?.capture,
                                  reservation: reservations[entry.id], followsChanges: automatic.contains(entry.id) ? true : nil)
        }
        guard store.save(records) else {
            model.statusMessage = store.problem ?? "Workspace changes are available only until you quit."
            return false
        }
        return true
    }

    @discardableResult func setPersistence(_ enable: Bool) -> Bool {
        guard let store else { return false }
        if enable {
            guard store.load().isEmpty, store.problem == nil else { return false }
            keepsWorkspaces = true
            guard saveWorkspaces() else { keepsWorkspaces = false; return false }
            defaults?.set(true, forKey: Self.keepKey)
        } else {
            guard store.save([]) else { return false }
            defaults?.removeObject(forKey: Self.keepKey)
            keepsWorkspaces = false
            bindings = WorkspaceBindings()
            memories.removeAll()
            automatic.removeAll()
            tracking.removeAll()
            reservations.removeAll()
            loginTask?.cancel()
            cancel()
        }
        return true
    }

    private func confirmPersistence() {
        suspended = true
        defer { suspended = false }
        let prompt = WorkspacePrompt(keepsWorkspaces ? "Forget all workspaces?" : "Keep workspaces on this Mac?",
            detail: keepsWorkspaces
                ? "Remove names, defaults and remembered arrangements. Your windows, Spaces and Saved Layouts stay in place."
                : "Save names and default layouts. Remembered arrangements include apps and window positions. BetterTile never saves pictures or window titles. Set sign-in options in Workspace Continuity.",
            icon: keepsWorkspaces ? "trash" : "internaldrive", action: keepsWorkspaces ? "Forget All" : "Keep Workspaces")
        prompt.destructive = keepsWorkspaces
        if present(prompt) == .alertFirstButtonReturn, !setPersistence(!keepsWorkspaces) {
            explain(store?.problem ?? "Workspace data could not be updated. The existing file was kept.")
        }
    }

    private func cancel() {
        windowMenu?.cancelTracking()
        windowMenu = nil
        dialog?.finish(.cancel)
        captureTask?.cancel()
        captureTask = nil
        changedWindows.removeAll()
        opening?.cancel()
        opening = nil
        cancelPicker()
        dismissDock()
    }

    /// Retire the held gesture without also closing an unrelated dialog.
    private func cancelPicker() {
        picker?.cancel()
        option?.cancel()
        command?.cancel()
    }

    private func disableShortcuts() {
        trigger = .off
        option?.stop()
        command?.stop()
        option = nil
        command = nil
        if gesture { picker?.cancel() }
    }

    func shortcutConflict(_ choice: Trigger) -> Bool {
        let config = model.configuration
        guard config.keyboardShortcutsEnabled else { return true }
        let base: ShortcutModifiers = choice == .command ? .command : .option
        return [base, base.union(.shift)].contains { modifiers in
            let key = BetterTileCore.KeyboardShortcut(keyCode: 48, modifiers: modifiers, keyLabel: "Tab")
            if choice == .option {
                return SavedLayoutShortcutPolicy.conflict(key, configuration: config, layouts: model.savedLayoutActions.store.values) != nil
            }
            // The explicit replacement is the one exception to the system reservation.
            let wheel = config.layoutWheel.triggers
            return config.shortcuts.contains { $0.shortcut.map { SavedLayoutShortcutPolicy.same($0, key) } == true }
                || model.savedLayoutActions.store.values.values.contains { $0.shortcut.map { SavedLayoutShortcutPolicy.same($0, key) } == true }
                || (config.layoutWheel.isEnabled && wheel.keyboardEnabled && wheel.keyboard == .modifiers
                    && modifiers.isSuperset(of: wheel.modifiers))
        }
    }

    func selectTrigger(_ choice: Trigger, interactive: Bool = true) {
        disableShortcuts()
        guard choice != .off else { return }
        guard model.workspaceAvailable, !shortcutConflict(choice) else {
            if interactive { explain("Check Accessibility and turn on BetterTile shortcuts. Choose a shortcut that’s free.") }
            return
        }
        switch choice {
        case .off: return
        case .option:
            let shortcut = WindowSwitcherShortcut { [weak self] event in
                guard let self, trigger == .option else { return }
                switch event {
                case let .step(reverse): step(reverse: reverse)
                case .release: release()
                case .cancel: if gesture { picker?.cancel() }
                }
            }
            if shortcut.start() { option = shortcut; trigger = choice }
        case .command:
            let shortcut = makeCommandShortcut { [weak self] event in
                guard let self, trigger == .command else { return }
                switch event {
                case let .step(reverse): step(reverse: reverse)
                case .release: release()
                case .keyEquivalent: handOffKeyEquivalent()
                case .cancel: if gesture { picker?.cancel() }
                }
            }
            shortcut.canBegin = { [weak self] in
                guard let self, trigger == .command, !suspended else { return false }
                return model.workspaceAvailable
            }
            shortcut.onInterruption = { [weak self] in
                guard let self, trigger == .command else { return }
                disableShortcuts()
                switching.problem = "macOS is handling Command-Tab. Choose Try Again to resume Window Switcher."
            }
            if shortcut.start() { command = shortcut; trigger = choice }
        }
        if interactive, trigger == .off { explain("The shortcut is unavailable. Check Accessibility and other window switchers.") }
    }

    /// A system-wide shortcut can take the key before it reaches our panel.
    /// Let Find or a click take over, then dismiss an unclaimed picker.
    private func handOffKeyEquivalent() {
        guard gesture, let picker else { return }
        gesture = false
        guard pickerDelay == nil else { picker.cancel(); return }
        pickerDelay = Task { [weak picker, clock = model.clock] in
            do { try await clock.sleep(for: .milliseconds(250)) } catch { return }
            if !Task.isCancelled { picker?.cancel() }
        }
    }

    private func step(reverse: Bool) {
        // Changes to shortcuts or layout bindings already invalidate a held gesture.
        if !gesture, shortcutConflict(trigger) { disableShortcuts(); return }
        guard model.workspaceAvailable, !suspended, !IsSecureEventInputEnabled() else { cancelPicker(); return }
        if let picker, gesture {
            picker.move(reverse ? .reverse : .forward, pointer: NSEvent.mouseLocation)
            presentHeldPicker?()
        } else {
            beginPicker(held: true, reverse: reverse)
        }
    }

    private func release() {
        guard !suspended, !IsSecureEventInputEnabled(), model.workspaceAvailable else { cancelPicker(); return }
        if gesture { picker?.commit() }
    }

    /// Keyboard browsing, the Dock list and an app hover have one desktop
    /// filter. A direct desktop hover always shows that specific desktop.
    /// Each panel resolves only the displays it mentions. A miss is valid for this
    /// presentation too. Never carry a missing or renamed label into the next one.
    private func panelDisplayName() -> (DisplayID) -> String? {
        let read = displayName
        var names: [DisplayID: String?] = [:]
        return { id in
            if let cached = names[id] { return cached }
            let name = read(id)
            names.updateValue(name, forKey: id)
            return name
        }
    }

    func switchingRows(_ source: WorkspaceObservation, app: String? = nil, loadMetadata: Bool = true) -> WorkspaceRows {
        WorkspaceRows(source, bindings: bindings, app: app, localOnly: !switching.remote,
                      loadMetadata: loadMetadata, displayName: panelDisplayName())
    }

    func beginPicker(held: Bool = false, reverse: Bool = false) {
        guard !suspended, !IsSecureEventInputEnabled() else { cancel(); return }
        let revealAt = model.clock.now + .milliseconds(95)
        visit?.cancel()
        picker?.cancel()
        dismissDock()
        guard let source = model.observeWorkspace(includeRemote: switching.remote) else {
            if !held { explain("Wait for the desktop to settle and check Accessibility.") }
            return
        }
        bindings.reconcile(source.desktop)
        // A quick tap never draws a row. Keep the same verified order and
        // resolve names and icons only if the picker actually opens.
        let initial = switchingRows(source, loadMetadata: !held)
        let candidates = initial.rows
        gesture = held
        let session = WindowSwitcherSession(rows: candidates, focusedID: source.focusedID,
                                           direction: reverse ? .reverse : .forward) { [weak self] id in
            guard let self else { return }
            pickerDelay?.cancel()
            pickerDelay = nil
            presentHeldPicker = nil
            picker = nil
            gesture = false
            clearThumbnails()
            panels.hideSwitcher()
            schedulePendingCapture()
            if let id { choose(id, from: source) }
        }
        picker = session
        let show = { [weak self, weak session] in
            guard let self, let session, picker === session else { return }
            presentHeldPicker = nil
            pickerDelay?.cancel()
            pickerDelay = nil
            guard model.workspaceAvailable, !suspended, !IsSecureEventInputEnabled() else { session.cancel(); return }
            let focused = source.windows.first { $0.id == source.focusedID }?.displayID
            guard let area = panels.switcherArea(focused), !area.isEmpty else { session.cancel(); return }
            let data = held ? switchingRows(source) : initial
            if held { session.updateRows(data.rows) }
            session.beginBrowsing(pointer: NSEvent.mouseLocation)
            thumbnails = model.thumbnails(for: source, rows: data.rows)
            let content = WindowSwitcherView(session: session, style: switching.switcherStyle, sizing: switching.switcherSize,
                availableWidth: max(1, area.width - 48), availableHeight: max(1, area.height - 48),
                thumbnails: thumbnails, otherWindows: { [weak self] in
                    self?.showOtherWindows(from: source)
                }, windowAction: { [weak self, weak session] action, id in
                    guard let self, let session, picker === session else { return }
                    panels.afterOptionRelease { [weak self, weak session] in
                        guard let self, let session, picker === session else { return }
                        guard !suspended, !IsSecureEventInputEnabled() else { cancelPicker(); return }
                        guard !NSEvent.modifierFlags.contains(.option), session.dismissForWindowAction(id) else {
                            NSSound.beep()
                            return
                        }
                        option?.cancel()
                        command?.cancel()
                        // Leave the application free to show a save sheet or minimize.
                        if !model.performSwitcherAction(action, on: id, from: source) { NSSound.beep() }
                    }
                }, icon: { data.icons[$0] })
            let view = content.workspaceGlass(model.configuration.overlayAppearance)
            let takeOver = { [weak self, weak session] in
                guard let self, let session, picker === session else { return }
                pickerDelay?.cancel()
                pickerDelay = nil
                guard gesture else { return }
                // Keep the picker open after typing, Find or a click.
                gesture = false
                option?.cancel()
                command?.cancel()
            }
            let modifier: NSEvent.ModifierFlags = held ? (trigger == .command ? .command : .option) : []
            panels.showSwitcher(content: AnyView(view), preferredSize: content.layout.size, in: area,
                                heldModifier: modifier, onTakeover: held ? takeOver : nil,
                                onCancel: { [weak session] in session?.cancel() })
            if gesture, picker === session { command?.beginBrowsing() }
        }
        if held {
            // One quick tap can commit without a panel. A second Tab is an
            // explicit request to browse, even while the first timer is pending.
            presentHeldPicker = show
            pickerDelay = Task { [weak self, weak session, clock = model.clock] in
                do { try await clock.sleep(until: revealAt, tolerance: nil) } catch { return }
                guard !Task.isCancelled, let self, let session, picker === session else { return }
                pickerDelay = nil
                presentHeldPicker?()
            }
        } else { show() }
    }

    func showOtherWindows(from source: WorkspaceObservation, app: String? = nil) {
        guard dialog == nil, opening == nil, !suspended, !IsSecureEventInputEnabled(),
              model.isWorkspaceCurrent(source.generation) else { return }
        let anchor = panels.windowMenuAnchor
        cancelPicker()
        dismissDock()
        // End tracking before restoring a window or opening Settings. A
        // desktop change, Quit or a lock can cancel tracking synchronously.
        let menu = NSMenu(title: "Window Actions")
        var selected: OtherWindow?
        var destination: SettingsDestination?
        let windows = model.otherWindows(from: source, app: app, includeRemote: switching.remote)
        if !windows.isEmpty {
            let labels = OtherWindow.labels(windows, displayName: panelDisplayName())
            for (window, label) in zip(windows, labels) {
                let item = WorkspaceMenuItem(title: label.title) { selected = window }
                item.subtitle = label.detail
                item.image = label.image?.copy() as? NSImage
                item.image?.size = .init(width: 20, height: 20)
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        menu.addItem(.sectionHeader(title: "Settings"))
        for page in SettingsDestination.switchingDestinations {
            menu.addItem(WorkspaceMenuItem(title: page.rawValue + "…") { destination = page })
        }
        windowMenu = menu
        suspended = true
        presentWindowMenu(menu, anchor)
        suspended = false
        guard windowMenu === menu else { return }
        windowMenu = nil
        guard !IsSecureEventInputEnabled(), model.isWorkspaceCurrent(source.generation) else { return }
        if let selected {
            chooseOtherWindow(selected, generation: source.generation)
        } else if let destination {
            model.requestedSettingsDestination = destination
            model.openSettings()
        }
    }

    private func chooseOtherWindow(_ choice: OtherWindow, generation: Int, fromDock: Bool = false) {
        if case .fullScreen = choice {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app"))
            return
        }
        let started = ProcessInfo.processInfo.systemUptime
        let focusSince = fromDock ? started : nil
        if case let .minimized(window, target, .some) = choice {
            guard let origin = model.restoreVisitOrigin(choice, generation: generation) else {
                model.statusMessage = "The window or desktop changed. Open the window menu again."
                return
            }
            let arrival = generation + 1
            navigate(from: origin, to: target.spaceID, started: started) { runtime, desktop, _ in
                guard desktop == target, runtime.model.isWorkspaceCurrent(arrival),
                      let arrived = runtime.model.observeWorkspace(includeRemote: false),
                      arrived.windows.contains(where: { $0.id == window.id && $0.isMinimized }) else { return }
                runtime.restore(.minimized(window, target), generation: arrival, focusSince: focusSince)
            }
            return
        }
        restore(choice, generation: generation, focusSince: focusSince)
    }

    private func restore(_ choice: OtherWindow, generation: Int, focusSince: TimeInterval?) {
        let requested: (@MainActor () -> Bool)?
        if let started = focusSince {
            requested = { [weak self] in
                guard let self, picker == nil, !suspended else { return false }
                return WindowCoordinator.noWorkspaceInput(since: started)
            }
        } else { requested = nil }
        opening = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { opening = nil } }
            guard !IsSecureEventInputEnabled(), !suspended else { return }
            let restored = await model.restoreOtherWindow(choice, generation: generation, focusIfRequested: requested)
            if requested?() == false { return }
            if !restored, !Task.isCancelled, model.isWorkspaceCurrent(generation) {
                model.statusMessage = "Couldn’t restore this window or app. Open the window menu again."
            }
        }
    }

    private func choose(_ id: WindowID, from source: WorkspaceObservation) {
        visit?.cancel()
        closeDrawer()
        if let row = source.inventory.rows.first(where: { $0.id == id }), row.location == .remote {
            let started = ProcessInfo.processInfo.systemUptime
            switch model.requestWorkspaceVisit(id, from: source) {
            case let .activated(verified):
                awaitWindow(id, from: verified, started: started, navigated: false)
            case .unavailable:
                reportUnavailable(on: row.displayID)
            case let .navigate(origin, space):
                visitWindow(id, from: source, origin: origin, space: space, started: started)
            }
        } else if !model.focusWorkspaceWindow(id, from: source) {
            model.statusMessage = "The selected window is no longer available. Open the switcher again."
            NSSound.beep()
        }
    }

    private func visitWindow(_ id: WindowID, from source: WorkspaceObservation, origin: SavedLayoutDesktop,
                             space: NativeSpaceID, started: TimeInterval) {
        navigate(from: origin, to: space, started: started) { runtime, desktop, _ in
            guard desktop.spaceID == space, desktop.displayID == origin.displayID else { return }
            runtime.awaitWindow(id, from: source, started: started, navigated: true)
        }
    }

    /// An accepted activation may stay on the current desktop. After a short
    /// grace period, make at most one verified visit. User input retires the
    /// request, including the final focus check after a desktop change.
    private func awaitWindow(_ id: WindowID, from source: WorkspaceObservation,
                             started: TimeInterval, navigated: Bool) {
        guard let row = source.inventory.rows.first(where: { $0.id == id }) else { return }
        visit = Task { [weak self, clock = model.clock] in
            let deadline = clock.now + .seconds(2)
            var delay = Duration.milliseconds(50)
            for attempt in 0..<40 {
                if attempt > 0 {
                    do { try await clock.sleep(until: min(deadline, clock.now + delay), tolerance: nil) } catch { return }
                }
                guard let self, !Task.isCancelled, !IsSecureEventInputEnabled(),
                      WindowCoordinator.noWorkspaceInput(since: started) else { return }
                if clock.now >= deadline { break }
                let status = model.verifyWorkspaceVisit(id, from: source, navigated: navigated) {
                    !Task.isCancelled && WindowCoordinator.noWorkspaceInput(since: started)
                }
                switch status {
                case .arrived, .cancelled: return
                case .waiting: break
                }
                // Before settlement we only check the generation. Once on
                // the destination, back off expensive Accessibility sweeps.
                if model.isWorkspaceCurrent(source.generation + 1) { delay = min(delay * 2, .milliseconds(400)) }
                if !navigated, attempt == 10, model.isWorkspaceCurrent(source.generation),
                   case let .navigate(origin, space) = model.requestWorkspaceVisit(id, from: source, afterActivation: true),
                   WindowCoordinator.noWorkspaceInput(since: started) {
                    visitWindow(id, from: source, origin: origin, space: space, started: started)
                    return
                }
            }
            if !Task.isCancelled, WindowCoordinator.noWorkspaceInput(since: started) {
                self?.reportUnavailable(on: row.displayID, window: true)
            }
        }
    }

    private func reportUnavailable(on display: DisplayID, window: Bool = false) {
        let message = window ? "Couldn’t reach that window" : "Couldn’t switch desktops"
        let detail = "The window or desktop changed. Choose it again."
        model.statusMessage = message + ". " + detail
        model.presentActionResult(succeeded: false, feedback: .failure(title: message, detail: detail), displayID: display)
    }

    /// Use the original recency order. If the selected member has since
    /// disappeared, the final focus check cancels without choosing a neighbor.
    @discardableResult func focusVisibleDesktop(_ target: SavedLayoutDesktop, from source: WorkspaceObservation,
                                                members: Set<WindowID>? = nil) -> Bool {
        guard !suspended, !IsSecureEventInputEnabled(), model.isWorkspaceCurrent(source.generation),
              source.desktop?.currentSpace(on: target.displayID) == target.spaceID,
              let row = source.inventory.rows.first(where: {
                  $0.displayID == target.displayID && $0.spaces == [target.spaceID] && $0.location == .visible
                      && !$0.isHiddenTab && !$0.isHidden && !$0.isMinimized && !$0.isFullScreen
                      && members?.contains($0.id) != false
              }) else { return false }
        return model.focusWorkspaceWindow(row.id, from: source)
    }

    private func openWorkspace(_ entry: WorkspaceCatalog.Entry) {
        guard let target = bindings.desktop(for: entry.id), let source = model.observeWorkspace() else { return }
        if source.desktop?.currentSpace(on: target.displayID) == target.spaceID {
            if !focusVisibleDesktop(target, from: source) {
                model.statusMessage = "That desktop is visible, but no window could be focused."
            }
            return
        }
        let rows = source.inventory.rows.filter { $0.location == .remote && $0.displayID == target.displayID
            && $0.spaces == [target.spaceID] && !$0.isFullScreen }
        if let candidate = rows.first(where: { row in
            source.windows.filter { $0.processIdentifier == row.processIdentifier }.count == 1
        }) { choose(candidate.id, from: source) }
        else if let (origin, proof) = model.navigationOrigin(on: target.displayID),
                proof.order.contains(target.spaceID) {
            navigate(from: origin, to: target.spaceID)
        } else { reportUnavailable(on: target.displayID) }
    }

    private func navigate(
        from origin: SavedLayoutDesktop, to target: NativeSpaceID?,
        started: TimeInterval = ProcessInfo.processInfo.systemUptime,
        completion: @escaping (WorkspaceRuntime, SavedLayoutDesktop, NativeDesktopObservation) -> Void = { _, _, _ in }
    ) {
        guard navigation == nil, !suspended else { return }
        visit?.cancel()
        cancel()
        suspended = true
        navigation = Task { [weak self] in
            guard let self else { return }
            defer { navigation = nil; suspended = false }
            let result = await model.navigateWorkspace(from: origin, to: target, started: started)
            guard !Task.isCancelled, target == nil || WindowCoordinator.noWorkspaceInput(since: started) else { return }
            guard let (desktop, observation) = result else {
                if target == nil {
                    model.statusMessage = "Check Mission Control before adding another desktop. BetterTile could not verify creation."
                    NSSound.beep()
                } else { reportUnavailable(on: origin.displayID) }
                return
            }
            bindings.reconcile(observation)
            completion(self, desktop, observation)
        }
    }

    private var dialog: WorkspaceDialogPanel?
    private weak var windowMenu: NSMenu?
    var presentWindowMenu: (NSMenu, NSPoint) -> Void = { menu, point in
        menu.popUp(positioning: nil, at: point, in: nil)
    }

    @discardableResult
    func present(_ prompt: WorkspacePrompt) -> NSApplication.ModalResponse {
        guard dialog == nil else { return .cancel }
        let previous = suspended
        suspended = true
        dismissDock()
        let panel = prompt.makePanel()
        dialog = panel
        defer { suspended = previous; dialog = nil }
        return panel.present()
    }

    private func addDesktop(for entry: WorkspaceCatalog.Entry? = nil, display: DisplayID? = nil) {
        guard navigation == nil, !suspended, model.workspaceAvailable else { return }
        if let entry, bindings.desktop(for: entry.id) != nil { return }
        let screens = NSScreen.screens
        let displayIDs = screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
                .map { DisplayID(rawValue: $0.stringValue) }
        }
        guard !screens.isEmpty, screens.count == displayIDs.count else { return }
        let preferred = display ?? model.workspaceDesktop()?.0.displayID
        let originalDisplays = model.workspaceDisplays()
        let prompt = WorkspacePrompt.creation(
            workspaceName: entry?.name, displayNames: screens.map(\.localizedName),
            preferredIndex: displayIDs.firstIndex(where: { $0 == preferred }) ?? 0,
            details: screens.map { "\(Int($0.frame.width)) × \(Int($0.frame.height))" })
        prompt.existingNames = bindings.catalog.entries.map(\.name)
        prompt.layouts = model.savedLayoutActions.entries
        guard present(prompt) == .alertFirstButtonReturn, prompt.isValid, displayIDs.indices.contains(prompt.selection),
              model.workspaceAvailable else { return }
        let display = displayIDs[prompt.selection]
        guard let original = originalDisplays.first(where: { $0.id == display }),
              model.workspaceDisplays().contains(where: {
                  $0.id == display && $0.frame == original.frame && $0.persistentIdentifier == original.persistentIdentifier
              }) else {
            explain("The displays changed. Choose a display again.")
            return
        }
        guard let (origin, proof) = model.navigationOrigin(on: display), proof.canAdd else {
            missionControl("Add a desktop manually", detail: "BetterTile could not verify a free slot on this display. Check its Spaces bar and use + if available.")
            return
        }
        navigate(from: origin, to: nil) { runtime, desktop, live in
            if let entry {
                guard runtime.bindings.rebind(entry.id, to: desktop, observation: live) else {
                    runtime.model.statusMessage = "Desktop added. Choose Use This Desktop in Desktop Workspaces."
                    return
                }
                runtime.model.statusMessage = "Linked “\(entry.name)” to the new desktop."
            } else if !prompt.trimmedName.isEmpty {
                guard let id = runtime.bindings.assign(name: prompt.trimmedName, to: desktop, observation: live) else {
                    runtime.model.statusMessage = "Desktop added. Choose Name This Desktop to finish."
                    return
                }
                let savedDefault = runtime.bindings.setDefault(prompt.defaultFile, for: id,
                    library: Set(runtime.model.savedLayoutActions.entries.map(\.file)))
                guard runtime.saveWorkspaces() else { return }
                runtime.model.statusMessage = savedDefault ? "Created “\(prompt.trimmedName)”." : "Workspace created. Choose a new default layout."
            } else {
                runtime.model.statusMessage = "Desktop added. Choose Name This Desktop to make it a workspace."
            }
        }
    }

    func reviewLogin(launchedAtLogin: Bool) {
        guard launchedAtLogin, !handledLogin, keepsWorkspaces else { return }
        handledLogin = true
        guard !reservations.isEmpty || bindings.catalog.entries.contains(where: \.remindAtSignIn) else { return }
        loginTask = Task { [weak self] in
            let start = ProcessInfo.processInfo.systemUptime
            // Login items race the first display notification. Wait for two
            // agreeing observations, with no polling on a normal launch.
            var previous: [DisplayID: [NativeSpaceID]]?
            for _ in 0..<12 {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self, !Task.isCancelled, keepsWorkspaces else { return }
                guard let topology = model.workspaceTopology() else { previous = nil; continue }
                if previous == topology.desktopOrder {
                    await prepareReservedWorkspaces(started: start)
                    return
                }
                previous = topology.desktopOrder
            }
            self?.model.statusMessage = "Check your displays, then choose Reconnect Desktops Now."
        }
    }

    func prepareReservedWorkspaces(started: TimeInterval = ProcessInfo.processInfo.systemUptime) async {
        guard keepsWorkspaces, !suspended, navigation == nil, picker == nil, opening == nil,
              model.workspaceAvailable, !Task.isCancelled else { return }
        suspended = true
        defer { suspended = false }
        dismissDock()
        let requested = reservations
        let screens = model.workspaceDisplays()
        for screen in screens {
            guard let uuid = screen.persistentIdentifier.flatMap(UUID.init(uuidString:)),
                  screens.filter({ $0.persistentIdentifier.flatMap(UUID.init(uuidString:)) == uuid }).count == 1 else { continue }
            let positions = requested.filter { $0.value.display == uuid }.mapValues(\.position)
            guard !positions.isEmpty, let (origin, proof) = model.navigationOrigin(on: screen.id),
                  let plan = WorkspacePreparation(baseline: proof, positions: positions, bindings: bindings) else { continue }
            var added: [NativeSpaceID] = []
            if !plan.missing.isEmpty {
                guard WindowCoordinator.noWorkspaceInput(since: started),
                      let result = await model.prepareWorkspaceDesktops(plan) else { break }
                added = result
            }
            guard !Task.isCancelled, keepsWorkspaces,
                  positions.keys.allSatisfy({ reservations[$0] == requested[$0] }),
                  model.workspaceDisplays().contains(where: { $0.id == origin.displayID && $0.persistentIdentifier == screen.persistentIdentifier }),
                  let live = model.workspaceTopology(),
                  bindings.finishPreparation(plan, additions: added, observation: live) else { break }
            for (index, id) in plan.missing.enumerated() {
                reservations[id] = .init(display: uuid, position: proof.order.count + index + 1)
            }
            if !added.isEmpty {
                guard saveWorkspaces() else { return }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
        }
        guard !Task.isCancelled else { return }
        let remaining = bindings.catalog.entries.filter {
            (requested[$0.id] != nil || $0.remindAtSignIn) && bindings.desktop(for: $0.id) == nil
        }
        if remaining.isEmpty { model.statusMessage = "Desktops reconnected." }
        else if remaining.contains(where: \.remindAtSignIn) {
            missionControl("Choose a desktop for each workspace", detail: "Go to the desktop you want. In Desktop Workspaces, choose Use This Desktop for the workspace.\n\n"
                + remaining.map(\.name).joined(separator: ", "))
        } else {
            model.statusMessage = "Some workspaces still need a desktop. Check your displays in Mission Control."
        }
    }

    func setReservation(_ slot: WorkspaceReservation?, for id: WorkspaceID) -> Bool {
        guard keepsWorkspaces, let entry = bindings.catalog.entries.first(where: { $0.id == id }),
              slot == nil || !reservations.contains(where: { $0.key != id && $0.value == slot }) else { return false }
        let old = reservations[id]
        reservations[id] = slot
        bindings.setSignInReminder(false, for: id)
        if saveWorkspaces() { return true }
        reservations[id] = old
        bindings.setSignInReminder(entry.remindAtSignIn, for: id)
        return false
    }

    private func position(for desktop: SavedLayoutDesktop, in proof: DesktopNavigation?) -> WorkspaceReservation? {
        let screens = model.workspaceDisplays()
        guard let index = proof?.order.firstIndex(of: desktop.spaceID),
              let screen = screens.first(where: { $0.id == desktop.displayID }),
              let uuid = screen.persistentIdentifier.flatMap(UUID.init(uuidString:)),
              screens.filter({ $0.persistentIdentifier.flatMap(UUID.init(uuidString:)) == uuid }).count == 1
        else { return nil }
        return .init(display: uuid, position: index + 1)
    }

    func continuitySettings(on display: DisplayID?) -> WorkspaceContinuitySettings? {
        guard !suspended, navigation == nil, opening == nil,
              let (desktop, observation) = model.workspaceDesktop(on: display) else { return nil }
        bindings.reconcile(observation)
        let entry = bindings.entry(for: desktop)
        let proof = DesktopNavigation(observation, display: desktop.displayID)
        let following = entry.map { automatic.contains($0.id) } ?? false
        return WorkspaceContinuitySettings(desktop: desktop, entry: entry, navigation: proof,
            position: position(for: desktop, in: proof), originalPosition: entry.flatMap { reservations[$0.id] },
            saved: keepsWorkspaces, following: following, paused: following && entry.flatMap { tracking[$0.id] } == nil,
            otherNames: bindings.catalog.entries.filter { $0.id != entry?.id }.map(\.name))
    }

    func showContinuity(on display: DisplayID?, suggestedFile: String? = nil, requiring target: SavedLayoutDesktop? = nil) {
        guard let settings = continuitySettings(on: display), target == nil || settings.desktop == target else {
            explain("Choose an available desktop and try again.")
            return
        }
        let layouts = model.savedLayoutActions.entries
        guard suggestedFile == nil || layouts.contains(where: { $0.file == suggestedFile }) else {
            explain("Save the layout and try again.")
            return
        }
        if let suggestedFile { settings.defaultFile = suggestedFile }
        continuityRequest = settings
        model.requestedSettingsDestination = .workspaces
        model.openSettings()
    }

    /// An explicit menu or Saved Layout request owns a particular desktop.
    /// The Settings window consumes it once, even if the page is already open.
    private var continuityRequest: WorkspaceContinuitySettings?
    func takeContinuityRequest() -> WorkspaceContinuitySettings? {
        defer { continuityRequest = nil }
        return continuityRequest
    }

    var hasWorkspaceStore: Bool { store != nil }

    /// Revalidate the form before touching the catalog. Saving an arrangement,
    /// a name, and a sign-in preference must succeed or fail together.
    func saveContinuity(_ settings: WorkspaceContinuitySettings, name: String, defaultFile: String?) -> String? {
        let desktop = settings.desktop
        let changed = "The desktop or its settings changed. Reload this desktop and try again."
        guard !suspended, navigation == nil, opening == nil,
              let (fresh, observation) = model.workspaceDesktop(on: desktop.displayID), fresh == desktop,
              bindings.entry(for: desktop) == settings.entry, settings.alreadySaved == keepsWorkspaces,
              !keepsWorkspaces || settings.keep,
              settings.originalPosition == settings.entry.flatMap({ reservations[$0.id] }),
              settings.wasFollowing == (settings.entry.map { automatic.contains($0.id) } ?? false)
        else { return changed }
        var next = bindings
        guard name.utf8.count <= 256, name.rangeOfCharacter(from: .controlCharacters) == nil,
              let id = next.assign(name: name, to: fresh, observation: observation) else {
            return "Choose a unique workspace name and try again."
        }
        if defaultFile != settings.entry?.defaultLayoutFile,
           !next.setDefault(defaultFile, for: id, library: Set(model.savedLayoutActions.entries.map(\.file))) {
            return "That Saved Layout is no longer available. Choose another layout."
        }

        let choice = settings.keep ? settings.signIn : .off
        var slot: WorkspaceReservation?
        if case let .reconnect(value) = choice {
            if value != settings.originalPosition {
                guard let proof = DesktopNavigation(observation, display: desktop.displayID),
                      proof == settings.navigation, value == settings.position,
                      value == position(for: fresh, in: proof) else { return changed }
            }
            guard !reservations.contains(where: { $0.key != id && $0.value == value }) else {
                return "Another workspace already reconnects to Desktop \(value.position) on that display."
            }
            slot = value
        }
        next.setSignInReminder(choice == .remind, for: id)
        let oldBindings = bindings
        let oldMemory = memories[id]
        let oldTracking = tracking[id]
        if settings.follow && !settings.wasFollowing {
            guard model.canRememberWorkspaceChanges,
                  let (memory, windows) = checkpoint(on: fresh, requiring: nil) else {
                return "Wait for the windows to settle, or turn off Keep arrangement updated and remember them later."
            }
            memories[id] = memory
            tracking[id] = windows
            automatic.insert(id)
        } else if !settings.follow {
            tracking[id] = nil
            automatic.remove(id)
        }
        bindings = next
        reservations[id] = slot
        let saved = settings.keep && !keepsWorkspaces ? setPersistence(true) : saveWorkspaces()
        guard saved else {
            bindings = oldBindings
            reservations[id] = settings.originalPosition
            memories[id] = oldMemory
            tracking[id] = oldTracking
            if settings.wasFollowing { automatic.insert(id) } else { automatic.remove(id) }
            return store?.problem ?? "BetterTile couldn’t save these changes. Check the workspaces file."
        }
        dockSchedule.invalidateTopology()
        model.statusMessage = "Saved “\(name)”."
        return nil
    }

    private func missionControl(_ title: String, detail: String) {
        suspended = true
        defer { suspended = false }
        let prompt = WorkspacePrompt(title, detail: detail, icon: "rectangle.3.group", action: "Open Mission Control")
        if present(prompt) == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app"))
        }
    }

    private func explain(_ message: String) {
        suspended = true
        defer { suspended = false }
        let prompt = WorkspacePrompt("Desktop Workspaces", detail: message, icon: "info.circle", action: "OK")
        prompt.dismissible = false
        present(prompt)
    }

    func chooseShortcut(_ choice: Trigger) {
        switching.problem = nil
        if choice == trigger && choice == switching.shortcut { return }
        let previous = trigger
        if choice != .off && (!model.workspaceAvailable || shortcutConflict(choice)) {
            switching.problem = "Check Accessibility and turn on BetterTile shortcuts. Choose a shortcut that’s free."
            return
        }
        selectTrigger(choice, interactive: false)
        guard trigger == choice else {
            if previous != .off { selectTrigger(previous, interactive: false) }
            switching.problem = "That shortcut is in use. Check other window switchers or choose a different shortcut."
            return
        }
        switching.shortcut = trigger
        defaults?.set(trigger.rawValue, forKey: Self.shortcutKey)
    }

    func setIncludeOtherDesktops(_ include: Bool) {
        guard switching.remote != include else { return }
        picker?.cancel()
        closeDrawer()
        switching.remote = include
        defaults?.set(include, forKey: Self.includeRemoteKey)
    }

    func setDesktopBarEnabled(_ enabled: Bool) {
        switching.problem = nil
        if enabled && !model.workspaceAvailable {
            switching.problem = "Check Accessibility and wait for the desktop to settle."
            return
        }
        if enabled != (dockTask != nil) { toggleDock() }
        switching.dock = dockTask != nil
        defaults?.set(switching.dock, forKey: Self.dockKey)
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "Desktop Workspaces")
        menu.delegate = self
        menu.autoenablesItems = false
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func action(_ title: String, checked: Bool = false, enabled: Bool = true,
                    _ body: @escaping (WorkspaceRuntime) -> Void) {
            let item = WorkspaceMenuItem(title: title) { [weak self] in
                if let self { body(self) }
            }
            item.isEnabled = enabled
            item.state = checked ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.sectionHeader(title: "Windows"))
        action("Window Switcher…") { $0.beginPicker() }
        action("Show Desktop Bar", checked: switching.dock) { $0.setDesktopBarEnabled(!$0.switching.dock) }
        let settings = NSMenu(title: "Switching & Dock")
        for page in SettingsDestination.switchingDestinations {
            settings.addItem(WorkspaceMenuItem(title: page.rawValue + "…") { [weak model] in
                model?.requestedSettingsDestination = page
                model?.openSettings()
            })
        }
        menu.addItem(withTitle: "Switching & Dock", action: nil, keyEquivalent: "").submenu = settings
        let context = model.workspaceDesktop()
        if let context { bindings.reconcile(context.1) }
        let current = context.flatMap { bindings.entry(for: $0.0) }
        menu.addItem(.sectionHeader(title: current?.name ?? "Current desktop"))
        action(current == nil ? "Name This Desktop…" : "Workspace Continuity…", enabled: context != nil) {
            if let desktop = context?.0 { $0.showContinuity(on: desktop.displayID, requiring: desktop) }
        }
        if context == nil {
            action("Focus an app on an available desktop", enabled: false) { _ in }
        }
        if let current, let (desktop, _) = context {
            if let file = current.defaultLayoutFile {
                let layout = model.savedLayoutActions.entries.first { $0.file == file }
                action(layout.map { "Apply “\($0.name)”" } ?? "Default layout unavailable", enabled: layout != nil) {
                    $0.apply(file, on: desktop)
                }
            }
            action("Remember Arrangement") { runtime in
                if !runtime.remember(current.id, on: desktop) {
                    runtime.explain("Wait for the windows to settle before remembering this arrangement.")
                }
            }
            if memories[current.id] != nil {
                action("Reopen Missing Apps…", enabled: opening == nil) { $0.confirmReopen(current.id, on: desktop) }
                action("Restore Arrangement") { runtime in
                    if !runtime.restore(current.id, on: desktop, review: runtime.reviewMatches) {
                        runtime.explain("Choose Reopen Missing Apps or open the matching windows here. Each remembered position needs one clear match.")
                    }
                }
                action("Forget Arrangement…") { $0.confirmRemoval(current, desktop: desktop, arrangementOnly: true) }
            }
            action("Remove Workspace…") { $0.confirmRemoval(current, desktop: desktop, arrangementOnly: false) }
        }
        let others = bindings.catalog.entries.filter { $0.id != current?.id }
        if !others.isEmpty { menu.addItem(.sectionHeader(title: "Other workspaces")) }
        for entry in others {
            if bindings.desktop(for: entry.id) != nil {
                action(entry.name) { $0.openWorkspace(entry) }
            } else {
                if reservations[entry.id] != nil || entry.remindAtSignIn {
                    action("Do Nothing at Sign-In for “\(entry.name)”") { _ = $0.setReservation(nil, for: entry.id) }
                }
                action("Use This Desktop for “\(entry.name)”", enabled: current == nil && context != nil) { runtime in
                    guard let (desktop, observation) = runtime.model.workspaceDesktop(), context?.0 == desktop,
                          runtime.bindings.rebind(entry.id, to: desktop, observation: observation) else { return }
                    runtime.dockSchedule.invalidateTopology()
                }
                action("Create Desktop for “\(entry.name)”…", enabled: navigation == nil && model.workspaceAvailable) {
                    $0.addDesktop(for: entry)
                }
            }
        }
        menu.addItem(.sectionHeader(title: "Manage desktops"))
        action("Add a Desktop…", enabled: navigation == nil && model.workspaceAvailable) { $0.addDesktop() }
        if !reservations.isEmpty {
            action("Reconnect Desktops Now", enabled: !suspended && navigation == nil) { runtime in
                runtime.loginTask?.cancel()
                runtime.loginTask = Task { [weak runtime] in await runtime?.prepareReservedWorkspaces() }
            }
        }
        action("Import Workspace Setup…", enabled: !suspended && navigation == nil) { runtime in
            runtime.suspended = true
            defer { runtime.suspended = false }
            runtime.chooseWorkspaceSetup()
        }
        if store != nil {
            action(keepsWorkspaces ? "Forget All Workspaces…" : "Keep Workspaces on This Mac…") { $0.confirmPersistence() }
            if let problem = store?.problem { action(problem, enabled: false) { _ in } }
        }
    }

    private func confirmRemoval(_ entry: WorkspaceCatalog.Entry, desktop: SavedLayoutDesktop, arrangementOnly: Bool) {
        let prompt = WorkspacePrompt(arrangementOnly ? "Forget the arrangement in “\(entry.name)”?" : "Remove “\(entry.name)”?",
            detail: arrangementOnly ? "Stop updating the remembered window positions and forget them. Your default layout stays available."
                : "Remove this name, its remembered arrangement and its sign-in choice. Your desktop, windows and Saved Layouts stay in place.",
            icon: "trash", action: arrangementOnly ? "Forget" : "Remove")
        prompt.destructive = true
        guard present(prompt) == .alertFirstButtonReturn, bindings.entry(for: desktop) == entry,
              model.workspaceDesktop(on: desktop.displayID)?.0 == desktop else { return }
        let id = entry.id
        let oldBindings = bindings
        let reservation = reservations[id]
        let memory = memories.removeValue(forKey: id)
        let followed = automatic.remove(id) != nil
        let windows = tracking.removeValue(forKey: id)
        if !arrangementOnly {
            reservations[id] = nil
            bindings.remove(id)
        }
        if !saveWorkspaces() {
            bindings = oldBindings
            reservations[id] = reservation
            memories[id] = memory
            tracking[id] = windows
            if followed { automatic.insert(id) }
            explain(store?.problem ?? "BetterTile couldn’t save the change.")
        }
    }

    /// Coalesce geometry notifications without reading windows on the gesture path.
    private func scheduleCapture(for window: WindowID) {
        guard !tracking.isEmpty, !suspended else { return }
        if !changedWindows.contains(window) {
            guard tracking.values.contains(where: { $0.contains(window) }) else { return }
            changedWindows.insert(window)
        }
        schedulePendingCapture()
    }

    /// A gesture on any display or an open switcher can outlast the delay.
    /// Resume on release or dismissal without polling the window system.
    func schedulePendingCapture() {
        guard !changedWindows.isEmpty else { return }
        lastGeometryChange = model.clock.now
        guard captureTask == nil else { return }
        captureTask = Task { [weak self, clock = model.clock] in
            while let change = self?.lastGeometryChange {
                do { try await clock.sleep(until: change + .milliseconds(800)) }
                catch { return }
                guard let self, !Task.isCancelled else { return }
                guard change == lastGeometryChange else { continue }
                captureTask = nil
                captureSettledChanges()
                return
            }
        }
    }

    func captureSettledChanges() {
        guard !changedWindows.isEmpty, !model.isWindowGestureActive, picker == nil else { return }
        let changed = changedWindows
        changedWindows.removeAll()
        guard !suspended, opening == nil, navigation == nil, model.canRememberWorkspaceChanges else { return }
        // Focus may have moved to another display. Use one fresh inventory
        // for the affected workspaces and validate each desktop separately.
        let targets = tracking.compactMap { id, expected -> (WorkspaceID, SavedLayoutDesktop, Set<WindowID>)? in
            guard !expected.isDisjoint(with: changed), automatic.contains(id),
                  let desktop = bindings.desktop(for: id) else { return nil }
            return (id, desktop, expected)
        }
        guard !targets.isEmpty, let inventory = try? model.savedLayoutApplier?.snapshot() else { return }
        let previous = memories
        var updated = false
        for (id, desktop, expected) in targets {
            guard let (memory, _) = checkpoint(on: desktop, requiring: expected, from: inventory),
                  memory.capture != memories[id]?.capture else { continue }
            memories[id] = memory
            updated = true
        }
        if updated, !saveWorkspaces() { memories = previous }
    }

    func setAutomatic(_ enabled: Bool, for id: WorkspaceID, on desktop: SavedLayoutDesktop) -> Bool {
        guard bindings.desktop(for: id) == desktop else { return false }
        if enabled {
            guard model.canRememberWorkspaceChanges else { return false }
            automatic.insert(id)
            guard remember(id, on: desktop) else { automatic.remove(id); return false }
            return true
        }
        guard automatic.remove(id) != nil else { return true }
        guard saveWorkspaces() else { automatic.insert(id); return false }
        tracking[id] = nil
        return true
    }

    /// Only follow the same live windows after an explicit Remember or Restore.
    /// Closing, minimizing or replacing a window must not erase a role.
    func remember(_ id: WorkspaceID, on desktop: SavedLayoutDesktop) -> Bool {
        guard bindings.desktop(for: id) == desktop, model.workspaceDesktop()?.0 == desktop,
              let (memory, windows) = checkpoint(on: desktop, requiring: nil) else { return false }
        let old = memories[id]
        memories[id] = memory
        guard saveWorkspaces() else { memories[id] = old; return false }
        if automatic.contains(id) { tracking[id] = windows }
        return true
    }

    private func checkpoint(on desktop: SavedLayoutDesktop, requiring expected: Set<WindowID>?,
                            from inventory: SavedLayoutApplySnapshot? = nil)
        -> (WorkspaceContinuityRecovery, Set<WindowID>)? {
        guard let setup = try? model.savedLayoutApplier?.captureSetup(
            displayID: desktop.displayID, requiring: desktop, from: inventory),
              setup.omitted == 0, !setup.checked.isEmpty,
              let input = try? SavedLayoutCaptureSelection.input(session: setup.session, windows: setup.windows,
                                                                 checked: setup.checked, workArea: setup.workArea),
              expected == nil || expected == Set(input.bundleIDs.keys),
              let memory = try? WorkspaceContinuityRecovery(capturing: input) else { return nil }
        return (memory, expected ?? Set(input.bundleIDs.keys))
    }

    typealias Review = (SavedLayoutDocument, [String: [WindowID]]) -> [String: WindowID]?

    func restore(_ id: WorkspaceID, on desktop: SavedLayoutDesktop,
                 choices: [String: WindowID] = [:], review: Review? = nil,
                 requiring verified: [SavedLayoutEligibleWindow]? = nil) -> Bool {
        guard bindings.desktop(for: id) == desktop, model.workspaceDesktop()?.0 == desktop,
              let saved = memories[id],
              let applier = model.savedLayoutApplier, !applier.isBusy,
              let setup = try? applier.captureSetup(displayID: desktop.displayID, requiring: desktop),
              setup.omitted == 0, verified == nil || verified == setup.windows else { return false }
        var attempt = saved
        guard let match = try? attempt.recover(in: setup.workArea, windows: setup.windows, choices: choices) else { return false }
        if !match.choicesNeeded.isEmpty, let review {
            guard match.pendingSlots == Set(match.choicesNeeded.keys),
                  setup.windows.count == saved.capture.slots.count else { return false }
            guard let selected = review(saved.capture, match.choicesNeeded) else { return true }
            guard selected.keys.count == match.choicesNeeded.count,
                  selected.allSatisfy({ match.choicesNeeded[$0.key]?.contains($0.value) == true }),
                  saved.capture == memories[id]?.capture else { return false }
            // Pin the unambiguous matches as well. Re-read all identities and the
            // desktop after the modal review before handing anything to Apply.
            var pinned = match.plan?.assignments ?? [:]
            pinned.merge(selected) { _, choice in choice }
            return restore(id, on: desktop, choices: pinned)
        }
        guard match.choicesNeeded.isEmpty, match.pendingSlots.isEmpty, let plan = match.plan,
              Set(plan.assignments.values) == Set(setup.windows.map(\.id)) else { return false }
        // A cancelled or partial transaction must never become a new checkpoint.
        tracking[id] = nil
        model.settingsSavedLayoutApplyStarted()
        applier.start(saved.capture, displayID: desktop.displayID, choices: plan.assignments, requiring: desktop) { [weak self] in
            guard let self, automatic.contains(id), memories[id]?.capture == saved.capture,
                  bindings.desktop(for: id) == desktop else { return }
            tracking[id] = Set(plan.assignments.values)
        }
        return true
    }

    private func reviewMatches(_ document: SavedLayoutDocument, candidates: [String: [WindowID]]) -> [String: WindowID]? {
        guard let source = model.observeWorkspace(includeRemote: false) else { return nil }
        let rows = WorkspaceRows(source, bindings: bindings).rows
        let prompt = WorkspacePrompt("Match windows to positions",
            detail: "Choose one window for each highlighted position. Nothing moves until you restore.",
            icon: "rectangle.split.2x1", action: "Restore")
        prompt.canSubmit = false
        var result: [String: WindowID] = [:]
        let content = WorkspaceMatchList(document: document, candidates: candidates, rows: rows) { [weak prompt] selections in
            result = selections
            prompt?.canSubmit = selections.count == candidates.count && Set(selections.values).count == selections.count
        }
        prompt.accessory = AnyView(content.frame(height: CGFloat(min(candidates.count * 62 + 12, 360))))
        guard present(prompt) == .alertFirstButtonReturn else { return nil }
        return result
    }

    /// Reopening is a separate user action. Never relaunch an app already
    /// running on another desktop or take its windows for this one.
    func missingApps(_ id: WorkspaceID, on desktop: SavedLayoutDesktop,
                     running: Set<String>) -> [ApplicationChoice] {
        guard bindings.desktop(for: id) == desktop, model.workspaceDesktop()?.0 == desktop,
              let capture = memories[id]?.capture, let applier = model.savedLayoutApplier else { return [] }
        return applier.appsToOpen(for: capture.slots, running: running)
    }

    private static func runningApps() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    private func confirmReopen(_ id: WorkspaceID, on desktop: SavedLayoutDesktop) {
        let apps = missingApps(id, on: desktop, running: Self.runningApps())
        guard !apps.isEmpty else {
            explain("No installed apps are missing. Open any needed windows on this desktop, then choose Restore Arrangement.")
            return
        }
        confirmOpening(apps, on: desktop, workspace: id) { runtime, app in
            runtime.missingApps(id, on: desktop, running: Self.runningApps()).contains(app)
        }
    }

    /// The two entry points share launch validation. Only a workspace
    /// checkpoint offers Restore. A layout always needs a new review.
    private func confirmOpening(_ apps: [ApplicationChoice], on desktop: SavedLayoutDesktop,
                                workspace: WorkspaceID? = nil,
                                valid: @escaping (WorkspaceRuntime, ApplicationChoice) -> Bool) {
        guard opening == nil, !apps.isEmpty else { return }
        let launcher = WorkspacePaneApplicationLauncher()
        let prompt = WorkspacePrompt(workspace == nil ? "Open missing apps?" : "Reopen missing apps?",
            detail: workspace == nil
                ? "Each app chooses which windows to open. Choose the layout again to review their positions."
                : "Each app chooses which documents to open. Reopen & Restore waits for matching windows here. Typing, clicking or changing desktops stops the restore.",
            icon: "arrow.counterclockwise", action: workspace == nil ? "Open Apps" : "Reopen Apps")
        prompt.accessory = AnyView(ScrollView {
            Text(apps.map(\.name).joined(separator: ", ")).fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: CGFloat(min(110, 20 + apps.count * 12))))
        if workspace != nil { prompt.alternative = "Reopen & Restore" }
        let choice = present(prompt)
        guard choice == .alertFirstButtonReturn || choice == .alertThirdButtonReturn else { return }
        let restoreRequested = workspace != nil && choice == .alertThirdButtonReturn
        let began = ProcessInfo.processInfo.systemUptime
        let baseline = restoreRequested
            ? try? model.savedLayoutApplier?.captureSetup(displayID: desktop.displayID, requiring: desktop) : nil
        if restoreRequested && (baseline?.omitted != 0 || !apps.allSatisfy({ valid(self, $0) })) {
            explain("The windows changed. Check this workspace before reopening apps.")
            return
        }
        opening = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { opening = nil } }
            var failed: [String] = []
            var launches: [(ApplicationChoice, PaneApplicationInstance)] = []
            for app in apps {
                guard !Task.isCancelled, !IsSecureEventInputEnabled(),
                      model.workspaceDesktop(on: desktop.displayID)?.0 == desktop else { return }
                guard valid(self, app) else { continue }
                do { launches.append((app, try await launcher.launch(app))) }
                catch { failed.append(app.name) }
            }
            guard !Task.isCancelled else { return }
            if !failed.isEmpty {
                explain("Couldn’t open " + failed.joined(separator: ", ") + ".")
            } else if let id = workspace, restoreRequested, let baseline {
                let restored = await restoreWhenReady(id, on: desktop, before: baseline.windows,
                    launched: launches.map(\.1.processIdentifier)) {
                    launches.count == apps.count && launches.allSatisfy { launcher.isAlive($0.1, of: $0.0) }
                        && WindowCoordinator.noWorkspaceInput(since: began)
                }
                if !Task.isCancelled && !restored {
                    model.statusMessage = "Apps reopened. Check the windows, then choose Restore Arrangement."
                }
            } else if workspace == nil {
                model.statusMessage = "Choose the layout again to review the available windows."
            }
        }
    }

    /// Wait for the same complete set twice. Reject any substitute process
    /// or a change to an existing window, even if the app names still match.
    func restoreWhenReady(
        _ id: WorkspaceID, on desktop: SavedLayoutDesktop, before: [SavedLayoutEligibleWindow],
        launched: [Int32], pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(350)) },
        continuing: () -> Bool
    ) async -> Bool {
        guard !launched.isEmpty, let checkpoint = memories[id]?.capture else { return false }
        var previous: [SavedLayoutEligibleWindow]?
        var lastRevision: Int?
        for step in 0..<30 {
            do { try await pause() } catch { return false }
            guard !Task.isCancelled, continuing(), model.workspaceAvailable, bindings.desktop(for: id) == desktop,
                  memories[id]?.capture == checkpoint else { return false }
            let revision = model.savedLayoutInventoryRevision
            if previous == nil && revision == lastRevision && step % 5 != 0 { continue }
            lastRevision = revision
            guard let setup = try? model.savedLayoutApplier?.captureSetup(displayID: desktop.displayID, requiring: desktop),
                  setup.omitted == 0 else { return false }
            guard before.allSatisfy({ old in setup.windows.contains { $0.id == old.id && $0.frame == old.frame } })
            else { return false }
            if setup.windows.count < checkpoint.slots.count { previous = nil; continue }
            guard setup.windows.count == checkpoint.slots.count else { return false }
            if previous != setup.windows { previous = setup.windows; continue }
            guard let source = model.observeWorkspace(includeRemote: false), source.desktop?.currentSpace(on: desktop.displayID) == desktop.spaceID
            else { return false }
            let newIDs = Set(setup.windows.map(\.id)).subtracting(before.map(\.id))
            let rows = source.inventory.rows.filter { newIDs.contains($0.id) && $0.location == .visible
                && $0.displayID == desktop.displayID && $0.spaces == [desktop.spaceID] }
            guard rows.count == newIDs.count, Set(rows.map(\.processIdentifier)) == Set(launched),
                  continuing(), !Task.isCancelled else { return false }
            return restore(id, on: desktop, requiring: setup.windows)
        }
        return false
    }

    private func apply(_ file: String, on desktop: SavedLayoutDesktop) {
        closeDrawer()
        if !model.applySavedLayoutAction(file, on: desktop) {
            explain("The layout or destination is unavailable. Check the current desktop and Saved Layouts.")
        }
    }

    private func toggleDock() {
        if let dockTask {
            dockTask.cancel()
            self.dockTask = nil
            dismissDock()
            return
        }
        guard model.workspaceAvailable else { explain("Check Accessibility and wait for the desktop to settle."); return }
        startDockChecks()
    }

    private func startDockChecks() {
        dockTask?.cancel()
        dockTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = self?.sampleDock() else { return }
                do { try await Task.sleep(for: delay) } catch { return }
            }
        }
    }

    private func clearThumbnails() {
        thumbnails?.close()
        thumbnails = nil
    }

    private func closeDrawer() {
        emptyDockApp = nil
        if picker == nil { clearThumbnails() }
        interaction = .closed
        drawerRows = nil
        drawerFrame = nil
        panels.hideDrawer()
    }

    /// Existing workspace notifications also cover Dock restarts and new tiles.
    func dockMayResize() {
        guard dockTask != nil else { return }
        emptyDockApp = nil
        dockSchedule.geometryChanged(at: .now)
        if observer.stopWaitingForMovement() { startDockChecks() }
    }

    private func dismissDock(resetSchedule: Bool = true) {
        if observer.stopWaitingForMovement(), resetSchedule, dockTask != nil { startDockChecks() }
        closeDrawer()
        placement = nil
        switching.barNotice = nil
        bar = nil
        barAppearance = nil
        barDisplay = nil
        if resetSchedule {
            lastPointer = nil
            dockSchedule = DockProbeSchedule()
        }
        lastDock = nil
        panels.hideDock()
    }

    func setDesktopBarStyle(_ style: DesktopBarStyle) {
        guard style != barStyle else { return }
        defaults?.set(style.rawValue, forKey: Self.styleKey)
        switching.style = style
        dismissDock()
    }

    func setMatchDockSize(_ match: Bool) {
        guard switching.matchDockSize != match else { return }
        switching.matchDockSize = match
        defaults?.set(match, forKey: Self.matchDockKey)
        dismissDock()
    }

    func setBarSize(_ size: SwitchingSize) {
        guard switching.barSize != size else { return }
        switching.barSize = size
        defaults?.set(size.rawValue, forKey: Self.barSizeKey)
        if !switching.matchDockSize { dismissDock() }
    }

    func setBarFinish(_ finish: DesktopBarFinish) {
        guard switching.barFinish != finish else { return }
        switching.barFinish = finish
        defaults?.set(finish.rawValue, forKey: Self.barFinishKey)
        dismissDock()
    }

    func setSwitcherSize(_ size: SwitchingSize) {
        switching.switcherSize = size
        defaults?.set(size.rawValue, forKey: Self.switcherSizeKey)
    }

    func setPreviewSize(_ size: SwitchingSize) {
        switching.previewSize = size
        defaults?.set(size.rawValue, forKey: Self.previewSizeKey)
        if case .preview(.application, _) = interaction { closeDrawer() }
    }

    func setPreviewStyle(_ style: DockWindowPreviewLayout.Style) {
        guard switching.previewStyle != style else { return }
        switching.previewStyle = style
        defaults?.set(style.rawValue, forKey: Self.previewStyleKey)
        if case .preview(.application, _) = interaction { closeDrawer() }
    }

    func setSwitcherStyle(_ style: WindowSwitcherStyle) {
        guard switching.switcherStyle != style else { return }
        switching.switcherStyle = style
        defaults?.set(style.rawValue, forKey: Self.switcherStyleKey)
    }

    func setDockPreviewAxis(_ axis: DockWindowPreviewLayout.Axis) {
        guard switching.previewAxis != axis else { return }
        switching.previewAxis = axis
        defaults?.set(axis.rawValue, forKey: Self.previewAxisKey)
        if case .preview(.application, _) = interaction { closeDrawer() }
    }

    func setDockHover(_ enabled: Bool) {
        switching.hoverApps = enabled
        defaults?.set(enabled, forKey: Self.hoverKey)
        if !enabled, interaction != .drawer { closeDrawer() }
    }

    /// A press carries the same desktop ID and order that were drawn.
    /// The coordinator verifies the destination again inside Mission Control.
    func visitDesktop(_ id: NativeSpaceID, from snapshot: DesktopBarSnapshot) {
        visitDesktop(id, expected: snapshot.navigation)
    }

    private func visitDesktop(_ id: NativeSpaceID, expected: DesktopNavigation) {
        closeDrawer()
        guard expected.current != id else { return }
        guard !suspended, model.workspaceAvailable, !IsSecureEventInputEnabled(),
              let (origin, live) = model.navigationOrigin(on: expected.display),
              let target = expected.destination(id, in: live) else {
            dismissDock()
            return
        }
        navigate(from: origin, to: target)
    }

    /// Moving between desktop cells needs no window lookup. Resolve the Dock
    /// only near its edge, at a dwell deadline or for a periodic health check.
    private func sampleDock() -> Duration {
        guard model.workspaceAvailable, !suspended, !IsSecureEventInputEnabled(), picker == nil else {
            if lastDock != nil { dismissDock() }
            return .milliseconds(250)
        }
        let cursor = NSEvent.mouseLocation
        let now = ContinuousClock.now
        let changed = lastPointer != cursor
        if changed || interaction != .closed { observer.stopWaitingForMovement() }
        let expired = interaction.deadline.map { now >= $0 } ?? false
        guard changed || expired || dockSchedule.isDue(at: now) else { return nextDockCheck(at: now) }
        lastPointer = cursor
        let screens = NSScreen.screens
        guard let main = screens.first?.frame else { dismissDock(); return .milliseconds(250) }
        let point = CoordinateConverter.pointToTopLeft(cursor, mainScreenFrame: main)
        // With auto-hide or several displays, the Dock can reveal itself on a
        // different screen. Check the outer edge even when its last frame is known.
        let near = lastDock?.insetBy(dx: -8, dy: -8).contains(point) == true || screens.contains { screen in
            let frame = screen.frame
            let margin: CGFloat = lastDock == nil ? 110 : 5
            return frame.contains(cursor) && (cursor.y <= frame.minY + margin || cursor.x <= frame.minX + margin
                || cursor.x >= frame.maxX - margin)
        }
        let read = dockSchedule.read(at: now, moved: changed, nearDock: near,
            overControl: placement?.control.contains(point) == true,
            trackingHover: interaction != .closed && interaction != .drawer, deadlineReached: expired)
        guard read != .none else { return nextDockCheck(at: now) }
        let clicked = interaction == .drawer
        guard let sample = observer.sample(pointer: hoverApps && !clicked ? point : nil,
                                            screens: screens, tracking: drawerFrame == nil ? nil : lastDock) else {
            if lastDock != nil { dismissDock(resetSchedule: false) }
            return .milliseconds(120)
        }
        if sample.isHiding {
            guard let drawerRows, model.isWorkspaceCurrent(drawerRows.source.generation) else {
                dismissDock(resetSchedule: false)
                return .milliseconds(120)
            }
            // Let the pointer travel from an auto-hiding Dock onto the
            // preview. A clicked drawer retains its own dismissal monitor.
            if case let .preview(item, _) = interaction {
                interaction.hover(drawerFrame?.contains(point) == true ? item : nil, at: now)
                guard case .preview = interaction else { dismissDock(resetSchedule: false); return .milliseconds(120) }
            }
            panels.hideControl()
            barAppearance = nil
            return .milliseconds(120)
        }
        let dock = sample.dock
        if read == .topology || lastDock != dock || barAppearance != model.configuration.overlayAppearance {
            guard placeDesktopBar(dock: dock, main: main, refresh: read == .topology) else {
                if lastDock != nil { dismissDock(resetSchedule: false) }
                return .milliseconds(180)
            }
        }
        guard interaction != .drawer else { return .milliseconds(160) }
        let target: HoverTarget?
        if case let .preview(active, _) = interaction, drawerFrame?.contains(point) == true { target = active }
        else if NSEvent.pressedMouseButtons != 0 { target = nil }
        else if let index = placement?.desktopIndex(at: point), let bar, bar.items.indices.contains(index) {
            target = .desktop(bar.items[index].id)
        } else { target = sample.hoveredBundleID.map(HoverTarget.application) }
        // An empty app stays quiet until the pointer leaves its icon or its
        // windows change. Do not keep scheduling sweeps for the same hover.
        if let emptyDockApp, target == .application(emptyDockApp) { return nextDockCheck(at: now) }
        emptyDockApp = nil
        // Give the pointer time to cross a row on its way to a card.
        // A strip above a full Dock can also sit between an app and its preview.
        if case let .preview(active, until) = interaction,
           case .desktop = target, target != active,
           (placement?.isInset == true || placement?.bar.wraps == true),
           until.map({ now < $0 }) ?? true {
            interaction.hover(nil, at: now)
        } else {
            interaction.hover(target, at: now)
        }
        if case let .preview(item, _) = interaction {
            if drawerFrame == nil {
                guard item == target, let display = barDisplay,
                      let area = DockPreviewArea(dock: dock, display: display, control: placement?.control,
                                                 tile: sample.hoveredFrame) else {
                    closeDrawer()
                    return .milliseconds(120)
                }
                switch item {
                case let .application(app):
                    showAppPreview(app, in: area, anchor: sample.hoveredFrame?.center ?? point, main: main)
                case let .desktop(id):
                    guard let index = bar?.items.firstIndex(where: { $0.id == id }),
                          let center = placement?.desktopCenter(at: index),
                          let frame = area.frame(size: .init(width: 288, height: DesktopPreviewCard.height),
                                                 at: center) else { closeDrawer(); return .milliseconds(120) }
                    showDesktopPreview(id, frame: frame, main: main)
                }
            }
        } else if drawerFrame != nil {
            clearThumbnails()
            drawerRows = nil
            drawerFrame = nil
            panels.hideDrawer()
        }
        return changed ? .milliseconds(40) : nextDockCheck(at: now)
    }

    private func nextDockCheck(at now: ContinuousClock.Instant) -> Duration {
        if let deadline = interaction.deadline { return min(.milliseconds(40), max(.milliseconds(1), now.duration(to: deadline))) }
        if case .preview = interaction { return .milliseconds(55) }
        if interaction == .closed, let delay = dockSchedule.idleDelay(at: now),
           observer.wakeOnMovement({ [weak self] in self?.startDockChecks() }) {
            return delay
        }
        return .milliseconds(115)
    }

    func placeDesktopBar(dock: BTRect, main: NSRect, refresh: Bool) -> Bool {
        let display: DisplaySnapshot
        let edge: DockCompanionPlacement.Edge
        let snapshot: DesktopBarSnapshot?
        if !refresh, let previous = barDisplay, let area = DockPreviewArea(dock: dock, display: previous) {
            display = previous
            edge = area.edge
            snapshot = bar
        } else {
            let displays = model.workspaceDisplays()
            // The Dock can fill its entire edge. It still owns the preview
            // even if there is no room for the Desktop Bar beside it.
            let candidates = displays.compactMap { screen in
                DockPreviewArea(dock: dock, display: screen).map { (screen, $0.edge) }
            }
            guard candidates.count == 1, let owner = candidates.first else { return false }
            (display, edge) = owner
            let observation = model.desktopBarTopology(displays: displays)
            guard observation?.isFullscreenSpace(on: display.id) != true else { return false }
            snapshot = observation.flatMap {
                DesktopBarSnapshot(display: display, observation: $0, bindings: bindings,
                                   sessions: model.desktopBarSessions(on: display.id), thumbnails: barStyle == .thumbnails)
            }
        }
        let named = snapshot?.items.firstIndex { $0.current && $0.name != nil }
        let position = DockCompanionPlacement(dock: dock, edge: edge, display: display,
            desktopCount: snapshot?.items.count ?? 0, style: barStyle, namedIndex: named,
            customThickness: switching.customThickness)
        if snapshot == nil && barStyle != .compact {
            switching.barNotice = "Numbers and Miniatures need a verified desktop order. BetterTile will check again automatically."
        } else if position?.bar.style != barStyle {
            switching.barNotice = "There isn’t enough room for this style on the current display. Try a smaller Dock."
        } else {
            switching.barNotice = nil
        }
        guard position != nil || hoverApps else { return false }
        lastDock = dock
        barDisplay = display
        let appearance = model.configuration.overlayAppearance
        // A full Dock can grow into a preview even when neither geometry
        // has room for the bar. Retire that preview before reusing the bar.
        if position != placement || snapshot?.navigation != bar?.navigation || drawerFrame?.intersection(dock) != nil {
            closeDrawer()
        }
        guard position != placement || snapshot != bar || barAppearance != appearance else { return true }
        placement = position
        bar = snapshot
        barAppearance = appearance
        guard let position else { panels.hideControl(); return true }
        let control = DesktopBar(placement: position, items: snapshot?.items ?? []) { [weak self] id in
            if let snapshot, self?.bar?.navigation == snapshot.navigation { self?.visitDesktop(id, from: snapshot) }
        } open: { [weak self] grid in self?.toggleDrawer(grid: grid) }
        .desktopBarGlass(appearance, bar: position.bar, finish: switching.barFinish)
        panels.showControl(frame: CoordinateConverter.toAppKit(position.control, mainScreenFrame: main),
                           content: AnyView(control))
        return true
    }

    /// A Dock hover is passive. It can't own an Option release like the key
    /// panel can. Require a new, unmodified click instead of queuing a close.
    @discardableResult
    func actOnDockWindow(_ action: WindowSwitcherAction, id: WindowID, revision: UInt64,
                         modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) -> Bool {
        guard let data = drawerRows, data.source.inventory.revision == revision,
              drawerFrame != nil, picker == nil, !suspended, !IsSecureEventInputEnabled(),
              !modifiers.contains(.option), model.isWorkspaceCurrent(data.source.generation),
              data.rows.contains(where: { $0.id == id && $0.canCloseOrMinimize }) else { return false }
        closeDrawer()
        return model.performSwitcherAction(action, on: id, from: data.source)
    }

    func showAppPreview(_ app: String, in area: DockPreviewArea, anchor: BTPoint, main: NSRect) {
        guard let source = model.observeWorkspace(includeRemote: switching.remote, app: app) else { closeDrawer(); return }
        bindings.reconcile(source.desktop)
        let data = switchingRows(source, app: app)
        drawerRows = data
        let other: () -> Void = { [weak self] in self?.showOtherWindows(from: source, app: app) }
        let frame: BTRect
        let view: AnyView
        if data.rows.isEmpty {
            let choices = model.otherWindows(from: source, app: app, includeRemote: switching.remote)
            guard !choices.isEmpty else {
                closeDrawer()
                emptyDockApp = app
                return
            }
            let labels = OtherWindow.labels(choices, fromDock: true, displayName: panelDisplayName())
            let actions = OtherWindowActions(labels: labels) {
                [weak self] index in
                guard let self, choices.indices.contains(index), !suspended, opening == nil,
                      drawerRows?.source.inventory.revision == source.inventory.revision,
                      !IsSecureEventInputEnabled(), model.isWorkspaceCurrent(source.generation) else { return }
                closeDrawer()
                chooseOtherWindow(choices[index], generation: source.generation, fromDock: true)
            }
            guard let bounds = area.frame(size: .init(width: 288, height: actions.height), at: anchor) else {
                closeDrawer()
                return
            }
            frame = bounds
            view = AnyView(actions)
        } else {
            // Keep Restore out of quick switching and thumbnail targets. A
            // minimized sibling should not disappear behind the overflow menu.
            var windows = data.drawer
            var restores: [WindowID: OtherWindow] = [:]
            if source.windows.contains(where: { $0.bundleIdentifier == app && $0.isMinimized }) {
                let choices = model.otherWindows(from: source, app: app, includeRemote: switching.remote, running: { [] })
                let labels = OtherWindow.labels(choices, fromDock: true, displayName: panelDisplayName())
                for (choice, label) in zip(choices, labels) {
                    guard case let .minimized(window, _, _) = choice else { continue }
                    restores[window.id] = choice
                    windows.append(.init(id: window.id, appName: label.detail, title: label.title,
                                         icon: label.image.map { Image(nsImage: $0) }, isRestore: true))
                }
            }
            thumbnails = model.thumbnails(for: source, rows: data.rows, dockPreview: true)
            guard let layout = DockWindowPreviewLayout(in: area, anchor: anchor, windowCount: windows.count,
                pictures: thumbnails != nil, axis: switching.previewAxis, scale: switching.previewSize.scale,
                style: switching.previewStyle) else {
                closeDrawer()
                return
            }
            frame = layout.frame
            view = AnyView(DockWindowPreview(layout: layout, windows: windows, thumbnails: thumbnails,
                otherWindows: other, windowAction: { [weak self] action, id in
                    if self?.actOnDockWindow(action, id: id, revision: source.inventory.revision) == false {
                        NSSound.beep()
                    }
                }, focus: { [weak self, restores] id in
                    guard let self, !suspended, opening == nil, !IsSecureEventInputEnabled(),
                          drawerRows?.source.inventory.revision == source.inventory.revision,
                          model.isWorkspaceCurrent(source.generation) else { return }
                    if let choice = restores[id] {
                        closeDrawer()
                        chooseOtherWindow(choice, generation: source.generation, fromDock: true)
                    } else {
                        choose(id, from: source)
                    }
                }).id(source.inventory.revision))
        }
        drawerFrame = frame
        panels.showDrawer(frame: CoordinateConverter.toAppKit(frame, mainScreenFrame: main),
                          content: AnyView(view.dockGlass(model.configuration.overlayAppearance, finish: switching.barFinish)))
    }

    private func showDesktopPreview(_ id: NativeSpaceID, frame: BTRect, main: NSRect) {
        guard let bar, let source = model.observeWorkspace(),
              let picture = DesktopPreviewContent(id, bar: bar, source: source) else {
            closeDrawer()
            dockSchedule.invalidateTopology()
            return
        }
        let data = WorkspaceRows(source, bindings: bindings, members: picture.members)
        drawerRows = data
        let ids = picture.members.map(\.id)
        thumbnails = model.thumbnails(for: source, rows: data.rows)
        let card = DesktopPreviewCard(item: picture.item, ids: ids, icons: ids.map { data.icons[$0] },
                                      thumbnails: thumbnails) { [weak self] in
            self?.visitDesktop(id, from: bar)
        }
        drawerFrame = frame
        panels.showDrawer(frame: CoordinateConverter.toAppKit(frame, mainScreenFrame: main),
                          content: AnyView(card.dockGlass(model.configuration.overlayAppearance, finish: switching.barFinish)))
    }

    func layoutRoutes(display: DisplayID, observation: NativeDesktopObservation) -> DesktopLayoutRoutes? {
        let sessions = observation.currentSpaceByDisplay.keys.flatMap { model.desktopBarSessions(on: $0) }
        return DesktopLayoutRoutes(display: display, observation: observation, bindings: bindings,
                                   sessions: sessions) { session in
            model.savedLayoutApplier?.activeLayoutFile(for: session, in: observation)
        }
    }

    private func chooseLayout(_ layout: SavedLayoutActionEntry, from routes: DesktopLayoutRoutes,
                              source: WorkspaceObservation) {
        closeDrawer()
        let display = routes.target.displayID
        let changed = "The desktop or layout changed. Choose the layout again."
        func available() -> Bool {
            guard !suspended, model.isWorkspaceCurrent(source.generation),
                  model.savedLayoutActions.entries.first(where: { $0.file == layout.file })?.document == layout.document,
                  let observation = model.workspaceTopology(),
                  let current = layoutRoutes(display: display, observation: observation) else { return false }
            return routes.stillMatches(layout.file, current)
        }
        guard available() else { model.statusMessage = changed; return }
        if let owners = routes.destinations[layout.file],
           let prompt = routes.prompt(for: layout, screenName: panelDisplayName()) {
            let answer = present(prompt)
            guard answer == .alertFirstButtonReturn || answer == .alertThirdButtonReturn else { return }
            guard available() else { model.statusMessage = changed; return }
            if answer == .alertFirstButtonReturn {
                guard owners.indices.contains(prompt.selection) else { return }
                let selected = owners[prompt.selection]
                guard selected.desktop != routes.target else { return }
                if selected.desktop == selected.origin {
                    guard let session = model.desktopBarSessions(on: selected.desktop.displayID)
                        .first(where: { $0.id == selected.session }),
                          let members = model.savedLayoutApplier?.activeLayoutWindows(for: session),
                          focusVisibleDesktop(selected.desktop, from: source, members: members) else {
                        model.statusMessage = "The layout is visible, but no matching window could be focused."
                        return
                    }
                } else {
                    navigate(from: selected.origin, to: selected.desktop.spaceID)
                }
                return
            }
        }
        do {
            let document = try model.savedLayoutActions.load(layout.file)
            guard document == layout.document, let applier = model.savedLayoutApplier else {
                explain(changed)
                return
            }
            let preview = try applier.preview(document, displayID: display,
                positions: .init(file: layout.file, store: .init(files: model.savedLayoutActions.files)),
                reviewing: routes.target)
            let empty = preview.slotsToOpen
            let apps = empty.isEmpty ? [] : applier.appsToOpen(for: empty, running: Self.runningApps())
            guard let review = preview.review,
                  let prompt = preview.confirmation(screenName: panelDisplayName(), canOpenApps: !apps.isEmpty) else {
                explain(preview.problem ?? "Wait for the layout to finish loading and try again.")
                return
            }
            let answer = present(prompt)
            if answer == .alertThirdButtonReturn, !apps.isEmpty {
                guard available() else { model.statusMessage = changed; return }
                confirmOpening(apps, on: routes.target) { runtime, app in
                    guard runtime.model.isWorkspaceCurrent(source.generation),
                          (try? runtime.model.savedLayoutActions.load(layout.file)) == document,
                          let applier = runtime.model.savedLayoutApplier else { return false }
                    return applier.appsToOpen(for: empty, running: Self.runningApps()).contains(app)
                }
                return
            }
            guard answer == .alertFirstButtonReturn, prompt.isValid else { return }
            guard available(), model.applySavedLayoutAction(layout.file, on: routes.target, reviewed: review) else {
                explain(changed)
                return
            }
        } catch {
            explain("Open Saved Layouts to check this layout and its windows.")
        }
    }

    private func toggleDrawer(grid: Bool) {
        guard let placement else { return }
        if interaction == .drawer {
            if grid == drawerGrid { closeDrawer(); return }
            clearThumbnails()
        } else {
            closeDrawer()
            interaction.clickCompanion()
        }
        drawerGrid = grid
        showDrawer(frame: placement.drawer, anchorY: placement.toolsCenter.y, grid: grid)
    }

    func workspaceActions(on display: DisplayID, observation: NativeDesktopObservation?) -> [DockCompanionDrawer.Action] {
        var workspaces: [DockCompanionDrawer.Action] = []
        var listed = Set<WorkspaceID>()
        // Every ordinary desktop on the Dock's display has a row, even on
        // first launch. An optional name replaces the number in that row.
        if let observation, let navigation = DesktopNavigation(observation, display: display) {
            for (index, space) in navigation.order.enumerated() {
                let desktop = SavedLayoutDesktop(displayID: display, spaceID: space)
                let entry = bindings.entry(for: desktop)
                if let entry { listed.insert(entry.id) }
                let name = entry?.name ?? "Desktop \(index + 1)"
                let here = space == navigation.current
                workspaces.append(.init(id: "desktop-\(space.rawValue)", title: name + (here ? " ✓" : " ↗"),
                                        verb: here ? "Current desktop" : "Visit desktop", number: index + 1,
                                        caption: entry?.name, current: here) { [weak self] in
                    self?.visitDesktop(space, expected: navigation)
                })
            }
        }
        for entry in bindings.catalog.entries where !listed.contains(entry.id) {
            guard let owner = bindings.desktop(for: entry.id) else {
                workspaces.append(.init(id: entry.id.rawValue.uuidString, title: entry.name + " · Create desktop…") { [weak self] in
                    self?.closeDrawer()
                    self?.addDesktop(for: entry)
                })
                continue
            }
            let here = owner.displayID == display
                && observation?.currentSpace(on: owner.displayID) == owner.spaceID
            workspaces.append(.init(id: entry.id.rawValue.uuidString, title: here ? entry.name + " ✓" : entry.name + " ↗") { [weak self] in
                self?.closeDrawer()
                if !here { self?.openWorkspace(entry) }
            })
        }
        return workspaces
    }

    private func showDrawer(frame: BTRect, anchorY: Double, grid: Bool) {
        guard let main = NSScreen.screens.first?.frame, let placement else { closeDrawer(); return }
        let data: WorkspaceRows
        if let previous = drawerRows, model.isWorkspaceCurrent(previous.source.generation) {
            data = previous
        } else {
            guard let source = model.observeWorkspace(includeRemote: switching.remote) else { closeDrawer(); return }
            bindings.reconcile(source.desktop)
            data = switchingRows(source)
            drawerRows = data
        }
        let source = data.source
        let workspaces = workspaceActions(on: placement.displayID, observation: source.desktop)
        var layouts: [DockCompanionDrawer.Action] = []
        if let observation = source.desktop,
           let routes = layoutRoutes(display: placement.displayID, observation: observation) {
            let file = bindings.entry(for: routes.target)?.defaultLayoutFile
            layouts = model.savedLayoutActions.entries.map { layout in
                let choices = routes.destinations[layout.file]
                let active = choices?.contains(where: { $0.desktop == routes.target }) == true
                let suffix = active ? " ✓" : (choices != nil ? " ↗" : (layout.file == file ? " · Default" : ""))
                let badge = active ? "checkmark.circle.fill" : (choices != nil ? "arrow.up.right.circle.fill"
                    : (layout.file == file ? "star.circle.fill" : nil))
                return .init(id: layout.file, title: layout.name + suffix, layout: layout.document,
                             verb: "Review Saved Layout", caption: layout.name, badge: badge) { [weak self] in
                    self?.chooseLayout(layout, from: routes, source: source)
                }
            }
        }
        thumbnails = grid ? nil : model.thumbnails(for: source, rows: data.rows)
        var view = DockCompanionDrawer(windows: data.drawer, workspaces: workspaces, savedLayouts: layouts,
            thumbnails: thumbnails, grid: grid, otherWindows: { [weak self] in
                self?.showOtherWindows(from: source)
            }, focus: { [weak self] id in self?.choose(id, from: source) })
        if grid, workspaces.contains(where: { $0.current }) {
            view.addDesktop = { [weak self] in
                guard let self, drawerRows?.source.inventory.revision == source.inventory.revision,
                      !IsSecureEventInputEnabled(), model.isWorkspaceCurrent(source.generation) else { return }
                closeDrawer()
                addDesktop(display: placement.displayID)
            }
        }
        let fitted = placement.fittedDrawer(in: frame, contentHeight: view.contentHeight, anchorY: anchorY)
        drawerFrame = fitted
        let rect = CoordinateConverter.toAppKit(fitted, mainScreenFrame: main)
        panels.showDrawer(frame: rect, content: AnyView(view.dockGlass(model.configuration.overlayAppearance, finish: switching.barFinish)),
                          onDismiss: { [weak self] in self?.closeDrawer() })
    }
}

@MainActor private final class WorkspaceMenuItem: NSMenuItem {
    private let performAction: () -> Void
    init(title: String, action: @escaping () -> Void) {
        performAction = action
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("Workspace controls are created in code") }
    @objc private func run() { performAction() }
}


/// All ambiguous positions share one review. The diagrams use the same
/// normalized geometry as Saved Layouts. Window titles live only in this view.
private struct WorkspaceMatchList: View {
    let document: SavedLayoutDocument
    let candidates: [String: [WindowID]]
    let rows: [WindowSwitcherRow]
    let changed: ([String: WindowID]) -> Void
    @State private var selections: [String: WindowID] = [:]

    private func position(_ slot: String) -> (NormalizedRect, String) {
        if let root = document.layout {
            for leaf in SavedLayoutCanvas.leaves(root, paneGap: document.paneGap) {
                let slots = SavedLayoutCanvas.slotIDs(in: leaf.node, document: document)
                if let index = slots.firstIndex(of: slot) {
                    return (leaf.rect, slots.count > 1 ? " · Tab \(index + 1)" : "")
                }
            }
        }
        let rect = (document.windows + document.floats).first { $0.slot == slot }?.rect
        return (rect ?? .init(x: 0, y: 0, width: 1, height: 1), "")
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(document.slots.map(\.id), id: \.self) { slot in
                    if let ids = candidates[slot] {
                        let options = rows.filter { ids.contains($0.id) }
                        let (rect, label) = position(slot)
                        HStack(spacing: 12) {
                            ZStack(alignment: .topLeading) {
                                RoundedRectangle(cornerRadius: 5).fill(.quaternary)
                                RoundedRectangle(cornerRadius: 3).fill(Color.accentColor)
                                    .frame(width: 68 * rect.width, height: 42 * rect.height)
                                    .offset(x: 68 * rect.x, y: 42 * rect.y)
                            }
                            .frame(width: 68, height: 42)
                            .accessibilityLabel("Position at \(Int(rect.x * 100)) percent from left and \(Int(rect.y * 100)) percent from top")
                            VStack(alignment: .leading, spacing: 3) {
                                Text((options.first?.appName ?? "Window") + label).font(.caption)
                                Picker("Window", selection: Binding<WindowID?>(
                                    get: { selections[slot] },
                                    set: { selections[slot] = $0; changed(selections) }
                                )) {
                                    Text("Choose a window…").tag(WindowID?.none)
                                    ForEach(options) { row in
                                        Text(row.displayTitle).tag(Optional(row.id))
                                            .disabled(selections[slot] != row.id && selections.values.contains(row.id))
                                    }
                                }.labelsHidden()
                            }
                        }.frame(height: 56)
                    }
                }
            }.padding(.horizontal, 4)
        }
    }
}
