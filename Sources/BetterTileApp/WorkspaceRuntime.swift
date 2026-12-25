// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import Carbon.HIToolbox
import BetterTileCore
import BetterTileMacOS
import QuartzCore
import SwiftUI
import os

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
            let workspace = desktop.flatMap { bindings.entry(for: $0)?.customName }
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

    /// Describe look-alike windows using the observation that the user
    /// will approve. The extra labels exist only during this Restore.
    func matchingRows(on displays: [DisplaySnapshot]) -> [WindowSwitcherRow] {
        struct Label: Hashable {
            let app: String
            let title: String
            let desktop: String
            init(_ row: WindowSwitcherRow) {
                app = row.appName
                title = row.displayTitle
                desktop = row.workspaceLabel
            }
        }
        let groups = Dictionary(grouping: rows, by: Label.init)
        let frames = Dictionary(source.windows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var order = [Label: Int]()
        return rows.map { row in
            let key = Label(row)
            guard let group = groups[key], group.count > 1 else { return row }
            order[key, default: 0] += 1
            var details = ["Window \(order[key, default: 0])"]
            if source.focusedID == row.id { details.append("Focused") }
            if let window = frames[row.id], let display = displays.first(where: { $0.id == window.displayID }),
               !display.frame.isEmpty, !window.frame.isEmpty,
               let width = Int(exactly: window.frame.size.width.rounded()),
               let height = Int(exactly: window.frame.size.height.rounded()) {
                let x = (window.frame.midX - display.frame.minX) / display.frame.size.width
                let y = (window.frame.midY - display.frame.minY) / display.frame.size.height
                let horizontal = x < 0.4 ? "left" : x > 0.6 ? "right" : ""
                let vertical = y < 0.4 ? "top" : y > 0.6 ? "bottom" : ""
                let position = [vertical, horizontal].filter { !$0.isEmpty }.joined(separator: " ")
                details.append(position.isEmpty ? "Center" : position.prefix(1).uppercased() + position.dropFirst())
                details.append("\(width) × \(height)")
            }
            details.append(row.displayTitle)
            return WindowSwitcherRow(id: row.id, appName: row.appName, title: details.joined(separator: " · "),
                                     workspaceLabel: row.workspaceLabel, destination: row.destination,
                                     canCloseOrMinimize: row.canCloseOrMinimize)
        }
    }

    var drawer: [DockCompanionDrawer.Window] {
        rows.map { row in
            .init(id: row.id, appName: row.appName, title: row.title, workspace: row.workspaceLabel, destination: row.destination,
                  icon: icons[row.id].map { Image(nsImage: $0) }, canCloseOrMinimize: row.canCloseOrMinimize)
        }
    }
}

/// A notification cancels only the current sleep. Multiple notifications
/// before the next check coalesce. The owning request still verifies the
/// desktop and binding, and cancellation of that request cancels its timer.
@MainActor final class WorkspaceVisitCheck {
    private let process: Int32?
    private var timer: Task<Void, Error>?

    /// A remote selection belongs to one visit. Only that placement's
    /// successful commit can allow the visit to confirm focus.
    struct TabSelection {
        let check: WorkspaceVisitCheck
        let bindingIsCurrent: @MainActor () -> Bool
        let requested: @MainActor () -> Bool

        @MainActor func allowsRaise() -> Bool {
            requested() && bindingIsCurrent() && requested()
        }
    }
    var focusRequested = false
    var selectingTab: WindowID?
    var tabCommit: (session: DesktopSessionID, revision: UInt64)?

    init(process: Int32? = nil) { self.process = process }

    func wake(process changed: Int32? = nil) {
        guard changed == nil || changed == process else { return }
        timer?.cancel()
    }

    func wait(until deadline: ContinuousClock.Instant, clock: BetterTileClock) async {
        guard !Task.isCancelled, clock.now < deadline else { return }
        let timer = Task { @MainActor in
            try await clock.sleep(until: deadline, tolerance: nil, isolation: #isolation)
        }
        self.timer = timer
        defer { self.timer = nil }
        await withTaskCancellationHandler {
            _ = await timer.result
        } onCancel: {
            timer.cancel()
        }
    }

    #if DEBUG
    private static let log = OSSignposter(subsystem: "com.lmckarma.BetterTile", category: "WindowSwitcher")
    #endif


    static func trace(_ event: StaticString, pending: WorkspaceVisitCheck? = nil) {
        #if DEBUG
        log.emitEvent(event)
        #endif
    }
}

@MainActor final class WorkspaceRuntime: NSObject, NSMenuDelegate {
    enum Trigger: String, CaseIterable {
        case off = "Off", option = "Option-Tab", command = "Replace Command-Tab"

        /// The keys, for a sentence. The titles above belong to the picker.
        var keyName: String { self == .command ? "Command-Tab" : "Option-Tab" }

        var keys: [BetterTileCore.KeyboardShortcut] {
            guard self != .off else { return [] }
            let base: ShortcutModifiers = self == .command ? .command : .option
            return [base, base.union(.shift)].map { .init(keyCode: 48, modifiers: $0, keyLabel: "Tab") }
        }
    }
    let model: BetterTileModel
    var displayName: @MainActor (DisplayID) -> String? = DisplayFingerprintReader.currentName(for:)
    let panels: WorkspacePanels
    private let secureInputEnabled: @MainActor () -> Bool
    var visitInputIsQuiet: @MainActor (TimeInterval) -> Bool = WindowCoordinator.noWorkspaceInput(since:)
    var bindings = WorkspaceBindings() { didSet { bindingsDidChange?() } }
    /// Tells the open menu bar panel about a new name. It must not read `bindings` in this call.
    var bindingsDidChange: (() -> Void)?
    let setup = WorkspaceSetupStatus()
    private var setupModes: [WorkspaceID: WorkspaceDefaultMode] = [:]
    private static let setupLaunchKey = "BetterTileSavedSetupApprovals"
    private let launchReview = WorkspaceLaunchReview()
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
    private static let switcherDisplayKey = "BetterTileWindowSwitcherDisplay"
    private static let switcherStyleKey = "BetterTileWindowSwitcherStyle"
    private static let switcherSizeKey = "BetterTileWindowSwitcherSize"
    private static let previewSizeKey = "BetterTileDockPreviewSize"
    private static let previewStyleKey = "BetterTileDockPreviewStyle"
    private static let matchDockKey = "BetterTileMatchDockSize"
    private static let barSizeKey = "BetterTileDesktopBarSize"
    private static let barPlacementKey = "BetterTileDesktopBarPlacement"
    private static let barDisplayKey = "BetterTileDesktopBarDisplay"
    private static let stayVisibleKey = "BetterTileDesktopBarStayVisible"
    private static let overflowKey = "BetterTileDesktopBarOverflow"
    private static let barFinishKey = "BetterTileDesktopBarFinish"
    private static let chevronKey = "BetterTileShowBarChevron"
    private static let foldedKey = "BetterTileFoldDesktopBar"
    private var option: WindowSwitcherShortcut?
    private var command: CommandTabShortcut?
    private var commandRetry: Task<Void, Never>?
    private static let firstCommandRetry = Duration.milliseconds(250)
    /// Command-Tab input that arrived while no picker could open. macOS no
    /// longer sees these keys, so they wait for the desktop to settle.
    private var commandWait: Task<Void, Never>?
    /// The Tab presses of the held gesture. True is reverse.
    private var heldSteps: [Bool] = []
    private var waitingInput: [(event: CommandTabShortcut.Event, since: TimeInterval?)] = []
    /// The wait took too long. macOS has Command-Tab until the desktop settles.
    private var commandWaitExpired = false { didSet { updateCommandPause() } }
    var makeCommandShortcut = CommandTabShortcut.init(onEvent:)
    var makeOptionShortcut = WindowSwitcherShortcut.init(onEvent:)
    private var thumbnails: WindowThumbnails?
    private(set) var picker: WindowSwitcherSession?
    private var pickerDelay: Task<Void, Never>?
    private var presentHeldPicker: (() -> Void)?
    private var reservations: [WorkspaceID: WorkspaceReservation] = [:]
    private var automatic: Set<WorkspaceID> = []
    private var tracking: [WorkspaceID: Set<WindowID>] = [:]
    private var changedWindows: Set<WindowID> = []
    private var lastGeometryChange = ContinuousClock.now
    private var captureTask: Task<Void, Never>?
    private var loginTask: Task<Void, Never>?
    private var navigation: Task<Void, Never>? { didSet { updateCommandPause() } }
    /// The bar is folding closed. Its panel keeps the open size until the
    /// shape rests, also when new desktops arrive on the way.
    private var foldIsClosing = false
    /// Where `navigation` goes while it is one visit to an existing desktop.
    private var travelling: SavedLayoutDesktop?
    /// True while a wheel slot or a shortcut starts a visit.
    private var startsFromKeys = false
    /// A visit that keys started and that waits for an app to bring its
    /// desktop. `navigation` holds the visits that BetterTile makes itself.
    private var keyActivation: WorkspaceVisitCheck?
    /// New input ended a visit whose desktop can still arrive. This task
    /// reports the failure if it does not. New work cancels it.
    private var interruptedVisit: Task<Void, Never>?
    /// The keys of that input are still down. Only the desktop commands read
    /// this mark; everything else works again at once.
    private var stopsNextPress = false
    /// From the start of a visit until its desktop must be visible.
    private static let arrivalLimit = Duration.milliseconds(1_500)
    private var visit: Task<Void, Never>?
    private var visitGeneration: UInt64 = 0
    private var opening: Task<Void, Never>?
    private static let includeRemoteKey = "BetterTileSwitcherOtherDesktops"
    /// Only the original hold can commit on release. After typing or a
    /// click, another Tab cycles the existing results until Return or Escape.
    private enum PickerInput { case inactive, held, interactive }
    private var pickerInput = PickerInput.inactive
    private var suspended = false { didSet { updateCommandPause() } }
    private var dockTask: Task<Void, Never>?
    let observer = DockCompanionObserver()
    /// Tests replace these to run the checks against a simulated Dock.
    var readPointer: @MainActor () -> NSPoint = { NSEvent.mouseLocation }
    /// AppKit frames. The primary display is first.
    var readScreens: @MainActor () -> [NSRect] = { NSScreen.screens.map(\.frame) }
    lazy var readDock: @MainActor (DockCompanionObserver.Request) async -> DockCompanionObserver.Reading = { [observer] in
        await observer.read($0)
    }
    /// Seconds on the display link's clock.
    var mediaTime: @MainActor () -> Double = CACurrentMediaTime
    var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private enum HoverTarget: Equatable, Sendable {
        case application(String)
        case desktop(NativeSpaceID)
    }
    var pointerButtonDown: @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    private var interaction = DockCompanionInteraction<HoverTarget>.closed {
        didSet { dropPreparedPreview() }
    }
    /// What the next preview needs, read and requested while the pointer
    /// rests on its target. It never outlives that hover.
    private struct PreparedPreview {
        let target: HoverTarget
        /// Nil when the read failed. The panel then reads again when it opens.
        let source: WorkspaceObservation?
        let thumbnails: WindowThumbnails?
        /// The model's count of window changes before the read.
        let revision: Int
    }
    private var prepared: PreparedPreview?
    private var pointerRest = PointerRest()
    /// The window list leaves hidden apps out, so their desktop is not known.
    var hasHiddenApps: @MainActor () -> Bool = {
        NSWorkspace.shared.runningApplications.contains { $0.activationPolicy == .regular && $0.isHidden }
    }
    /// Tests supply pictures without a window server.
    lazy var makeThumbnails: @MainActor (WorkspaceObservation, [WindowSwitcherRow], Bool) -> WindowThumbnails? = { [weak model] in
        model?.thumbnails(for: $0, rows: $1, dockPreview: $2)
    }
    private(set) var bar: DesktopBarSnapshot?
    private var barAppearance: OverlayAppearance?
    private var barDisplay: DisplaySnapshot?
    /// The placement the bar was last put at. A new choice keeps no old end.
    private var barPlacementInUse: DesktopBarPlacement?
    private static let styleKey = "BetterTileDesktopBarStyle"
    private static let independentHoverKey = "BetterTileShowDockWindowPreviews"
    private static let previewAxisKey = "BetterTileDockPreviewAxis"
    var barStyle: DesktopBarStyle { switching.style }
    var hoverApps: Bool { switching.hoverApps }
    private(set) var placement: DockCompanionPlacement?
    private var barNavigation: DesktopBarNavigation?
    private(set) var drawerFrame: BTRect?
    private var previewLayout: DockWindowPreviewLayout?
    private var emptyDockApp: String?
    /// The edge bar stays for an open preview or the keyboard. Its own time
    /// to leave starts only when that ends.
    private var railIsHeld = false
    /// The pointer that opened the bar or chose a desktop still rests on a
    /// number. It asks for a preview only once it moves.
    private var restingPointer: BTPoint?
    private var drawerGrid = false
    private let drawerSearch = DockDrawerSearch()
    /// A list/grid toggle is still the same presentation. No second AX sweep.
    private(set) var drawerRows: WorkspaceRows?
    private var lastPointer: NSPoint?
    private var dockSchedule = DockProbeSchedule()
    let barClock = DesktopBarClock()
    /// The Dock's own slide while the bar rides with it. Nil at rest and
    /// while the bar stays behind for the pointer.
    private var dockSlide: DockSlide?
    /// Where the bar is drawn. Dock samples and the pointer set its course.
    private(set) var barSlide = DesktopBarSlide()
    /// A bar that was only interrupted comes back in place.
    private var barLeftAt: ContinuousClock.Instant?
    /// The desktop may have changed under the bar. Read it again.
    private var barChangedDesktop = false
    /// Settings, a lock or a new Dock retire a read that is still running.
    private var dockRevision = 0
    /// Check the pointer or a hiding Dock at display speed until then.
    private var watchUntil: ContinuousClock.Instant?
    private var dockHides = false
    private var dockMissedAt: ContinuousClock.Instant?
    private var tileLeftAt: ContinuousClock.Instant?
    private var previewArea: DockPreviewArea?
    private var previewAnchor: BTPoint?
    private var previewDisplay: DisplaySnapshot?
    private var previewIsStale = false
    private var previewMenuIsOpen = false
    /// Draw the open switcher again after its view options change.
    private var refreshPicker: (() -> Void)?
    /// The menu of one window in the open switcher.
    private(set) var openPickerMenu: ((WindowID) -> Void)?
    /// The pointer may have left during a pause and be still now.
    private var checksAfterPause = false
    private var approach = DesktopBarApproach()
    private var holdingRetreatingDock = false
    /// The last desktop clicked while the bar could not act yet. The first
    /// check that lets the bar act again visits it.
    private var keptDesktop: KeptDesktop?
    private struct KeptDesktop {
        let id: NativeSpaceID
        let display: DisplayID
        let order: [NativeSpaceID]
        let clicked: TimeInterval
        let expires: ContinuousClock.Instant
        /// The desktops that can be current when the bar can act again.
        let places: Set<NativeSpaceID>
    }
    /// Where the last visit started and where it was going.
    private var visitPlaces: Set<NativeSpaceID> = []
    /// A bar that the pointer held keeps its frame until the pointer leaves it.
    private var keepsBarFrame = false
    /// Longer than one visit needs to arrive. A later click is no longer
    /// what the user saw.
    private static let longestKeep = Duration.seconds(2)
    private var edgeDisplays: [DisplaySnapshot] = []
    private var edgeTopology: NativeDesktopObservation?
    private var edgeUntil: ContinuousClock.Instant?
    private var lastMotionChange = ContinuousClock.now
    private var pointerNearDock = false
    private var lastDock: BTRect?
    private var lastTile: BTRect?
    private var lastSlidingDock: BTRect?

    init(model: BetterTileModel, defaults: UserDefaults? = nil, store: WorkspaceStore? = nil,
         panels: WorkspacePanels = WorkspacePanels(),
         secureInputEnabled: @escaping @MainActor () -> Bool = { IsSecureEventInputEnabled() }) {
        self.model = model
        self.secureInputEnabled = secureInputEnabled
        self.panels = panels
        self.defaults = defaults
        self.store = store
        if let value = defaults?.string(forKey: Self.styleKey), let style = DesktopBarStyle(rawValue: value) {
            switching.style = style
        }
        switching.previewAxis = defaults?.string(forKey: Self.previewAxisKey)
            .flatMap(DockWindowPreviewLayout.Axis.init(rawValue:)) ?? .horizontal
        switching.dock = defaults?.bool(forKey: Self.dockKey) == true
        switching.hoverApps = defaults?.bool(forKey: Self.independentHoverKey) == true
        switching.remote = defaults?.object(forKey: Self.includeRemoteKey) as? Bool ?? true
        switching.shortcut = defaults?.string(forKey: Self.shortcutKey).flatMap(Trigger.init(rawValue:)) ?? .off
        switching.switcherDisplay = defaults?.string(forKey: Self.switcherDisplayKey)
            .flatMap(SwitcherDisplay.init(rawValue:)) ?? .pointer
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
        switching.showsChevron = defaults?.bool(forKey: Self.chevronKey) == true
        switching.barFolded = switching.showsChevron && defaults?.bool(forKey: Self.foldedKey) == true
        switching.barPlacement = defaults?.string(forKey: Self.barPlacementKey)
            .flatMap(DesktopBarPlacement.init(rawValue:)) ?? .dock
        switching.barDisplay = defaults?.string(forKey: Self.barDisplayKey)
            .flatMap(DesktopBarDisplay.init(rawValue:)) ?? .main
        switching.stayVisible = defaults?.object(forKey: Self.stayVisibleKey) as? Bool ?? false
        switching.barOverflow = defaults?.string(forKey: Self.overflowKey)
            .flatMap(DesktopBarOverflow.init(rawValue:)) ?? .pages
        switching.barSize = size(Self.barSizeKey)
        switching.barFinish = defaults?.string(forKey: Self.barFinishKey)
            .flatMap(DesktopBarFinish.init(rawValue:)) ?? .clear
        super.init()
        if defaults?.bool(forKey: Self.keepKey) == true, let store {
            let records = store.load()
            if let problem = store.problem {
                keepsWorkspaces = true
                pauseLaunchRestore(problem)
            } else {
                installWorkspaceRecords(records)
            }
        } else if let store {
            store.recognizeEmptyStore()
            if !store.isCurrent() {
                setup.problem = "This Mac has a workspaces file. Choose Reload to review it before saving. No apps will open."
            }
        }
        model.windowPreviews.invalidate = { [weak self] in self?.thumbnails?.close() }
        model.workspaceShortcutChanged = { [weak self] in
            guard let self else { return }
            guard trigger != .off else {
                // The change can end the conflict that paused the switcher.
                if switching.shortcutFailure == nil || switching.shortcut == .command { resumeShortcut() }
                return
            }
            // Applying a layout or changing Spaces only pauses new chords.
            // A shortcut recording or a binding conflict releases the reservation.
            if self.model.isShortcutCaptureActive || shortcutConflict(trigger) { disableShortcuts() }
        }
        model.workspaceRuntime = self
        // The switcher's keys are known only now.
        if !model.commandSettings.settings.shortcuts.isEmpty { model.refreshSavedLayoutActions() }
        model.workspaceGeometryChanged = { [weak self] in self?.scheduleCapture(for: $0) }
        model.workspaceResumed = { [weak self] in self?.resumePreferences() }
        model.workspaceInterrupted = { [weak self] stop in
            guard let self else { return }
            guard stop else {
                self.waitWithHeldCommand()
                self.cancel()
                // Sleep and lock stop the tap. Take the keys back before the
                // displays settle, so an early press waits instead.
                if switching.shortcut == .command { self.resumeShortcut() }
                return
            }
            // Access can also return. Like a lock or sleep, that relinks only
            // desktops that `resumeBindings` finds unchanged. Automatic
            // arrangement updates stay paused until the user resumes them.
            self.stop(preservingDesktops: true)
            if !self.model.hasAccessibilityPermission { tracking.removeAll() }
        }
    }

    private func pauseLaunchRestore(_ problem: String) {
        launchReview.cancel()
        setup.restoreOnLaunch = .off
        setup.choiceWhileUnreadable = RestoreOnLaunch.choiceWhileUnreadable(defaults)
        setup.problem = problem
    }

    private func installWorkspaceRecords(_ records: [WorkspaceStore.Record]) {
        memories.removeAll()
        setupModes.removeAll()
        automatic.removeAll()
        tracking.removeAll()
        reservations.removeAll()
        keepsWorkspaces = true
        var entries: [WorkspaceCatalog.Entry] = []
        for record in records {
            let id = WorkspaceID(rawValue: record.id)
            var entry = WorkspaceCatalog.Entry(id: id, name: record.name, remindAtSignIn: record.remindAtSignIn,
                                               defaultMode: record.defaultMode, usesDesktopNumber: record.usesDesktopNumber == true)
            if let file = record.defaultLayoutFile { entry.setDefaultLayoutFile(file, in: [file]) }
            entries.append(entry)
            reservations[id] = record.reservation
            setupModes[id] = record.setupMode
            if record.followsChanges == true { automatic.insert(id) }
            if let document = record.checkpoint { memories[id] = try? .init(restoring: document) }
        }
        bindings = WorkspaceBindings(entries: entries)
        updateStoredSetup(records)
    }

    private func updateStoredSetup(_ records: [WorkspaceStore.Record], explicitSave: Bool = false) {
        // Only Save Current Setup can carry an existing opt-in forward.
        // Never bind an old preference to a replacement file on reload.
        let renew = explicitSave && setup.restoreOnLaunch == .last
            && RestoreOnLaunch.read(defaults, saveID: setup.saveID) == .last
        setup.update(records)
        if renew {
            RestoreOnLaunch.last.save(in: defaults, saveID: setup.saveID)
        }
        setup.restoreOnLaunch = RestoreOnLaunch.read(defaults, saveID: setup.saveID) {
            setup.problem = "Restore Last turned off because the saved setup changed."
        }
    }

    /// An explicit Reload can accept a valid replacement file. Never extend
    /// launch consent to a replacement, or discard live edits on a read error.
    func reloadSetupIfChanged() -> String? {
        guard let store, !store.isCurrent() else {
            setup.problem = nil
            return nil
        }
        guard !setup.busy, !suspended, navigation == nil, opening == nil else {
            return "Check the workspaces file and finish any changes before reloading."
        }
        let records = store.load()
        if let problem = store.problem {
            if keepsWorkspaces { pauseLaunchRestore(problem) }
            return problem
        }
        launchReview.cancel()
        loginTask?.cancel()
        interruptedBindings = nil
        if !keepsWorkspaces {
            // Reload after preferences were reset is explicit. A recovered
            // file alone cannot authorize launching apps or a sign-in offer.
            defaults?.removeObject(forKey: Self.setupLaunchKey)
            RestoreOnLaunch.clear(in: defaults)
            defaults?.set(true, forKey: Self.keepKey)
        }
        installWorkspaceRecords(records)
        dockSchedule.invalidateTopology()
        return nil
    }

    func savedDesktop(_ desktop: SavedLayoutDesktop) -> (mode: LayoutMode, document: SavedLayoutDocument?)? {
        guard let entry = bindings.entry(for: desktop), let mode = setupModes[entry.id] else { return nil }
        return (mode.mode, memories[entry.id]?.capture)
    }

    func finishBeforeQuit() {
        if !changedWindows.isEmpty { captureSettledChanges() }
        stop()
    }

    func stop(preservingDesktops: Bool = false) {
        loginTask?.cancel()
        navigation?.cancel()
        cancelVisit()
        cancel()
        dismissDock()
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

    func resumeBindings() {
        guard model.workspaceAvailable else { return }
        if var previous = interruptedBindings {
            interruptedBindings = nil
            if previous.catalog.entries == bindings.catalog.entries {
                previous.reconcile(model.desktopBarTopology(displays: model.workspaceDisplays()))
                bindings = previous
            }
            tracking = tracking.filter { bindings.desktop(for: $0.key) != nil }
        }
        if hasUnlinkedSetup, let observation = model.workspaceTopology() {
            connectSavedSetup(in: observation)
        }
    }

    func resumePreferences() {
        guard model.workspaceAvailable else {
            // Nothing calls this again when a desktop change ends.
            if switching.shortcut == .command { resumeShortcut() }
            return
        }
        resumeBindings()
        if dockTask == nil, switching.dock || hoverApps { startDockChecks() }
        resumeShortcut()
    }

    private func resumeShortcut(retryAfter delay: Duration = firstCommandRetry) {
        guard trigger == .off, switching.shortcut != .off, !model.isShortcutCaptureActive,
              canStart(switching.shortcut), !shortcutConflict(switching.shortcut) else { return }
        let reason = switching.shortcutFailure
        selectTrigger(switching.shortcut, interactive: false)
        guard trigger == .off, switching.shortcut == .command else { return }
        // A retry that fails tells nothing new. Keep the first reason.
        if let reason { switching.shortcutFailure = reason }
        retryCommand(after: delay)
    }

    /// Command-Tab can start while the desktop settles, because its presses wait.
    /// A locked screen or another user's session keeps its own keys.
    private func canStart(_ choice: Trigger) -> Bool {
        model.workspaceAvailable || (choice == .command && model.hasAccessibilityPermission && model.isSessionActive)
    }

    private func retryCommand(after delay: Duration = firstCommandRetry) {
        commandRetry?.cancel()
        commandRetry = Task { [weak self, clock = model.clock] in
            do { try await clock.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.resumeShortcut(retryAfter: min(delay * 2, .seconds(30)))
        }
    }

    /// Why the chosen shortcut is off now. Nil while it works. It is read
    /// from the live state, so it cannot outlive its cause.
    var shortcutPauseReason: String? {
        guard switching.shortcut != .off, trigger == .off else { return nil }
        guard model.hasAccessibilityPermission else { return "Allow Accessibility access for BetterTile to use it." }
        return shortcutConflictDetail(switching.shortcut) ?? switching.shortcutFailure
            ?? "It returns when the desktop settles."
    }

    @discardableResult func saveWorkspaces() -> Bool {
        guard keepsWorkspaces, let store else { return true }
        let records = workspaceRecords()
        guard store.save(records) else {
            model.statusMessage = store.problem ?? "Workspace changes are available only until you quit."
            return false
        }
        updateStoredSetup(records)
        return true
    }

    private func workspaceRecords() -> [WorkspaceStore.Record] {
        bindings.catalog.entries.map { entry in
            WorkspaceStore.Record(id: entry.id.rawValue, name: entry.name, defaultLayoutFile: entry.defaultLayoutFile,
                                  remindAtSignIn: entry.remindAtSignIn, checkpoint: memories[entry.id]?.capture,
                                  reservation: reservations[entry.id], followsChanges: automatic.contains(entry.id) ? true : nil,
                                  defaultMode: entry.defaultMode, setupMode: setupModes[entry.id],
                                  usesDesktopNumber: entry.usesDesktopNumber ? true : nil)
        }
    }

    @discardableResult func setPersistence(_ enable: Bool) -> Bool {
        guard let store, !setup.busy else { return false }
        if enable {
            guard store.load().isEmpty, store.problem == nil else { return false }
            keepsWorkspaces = true
            guard saveWorkspaces() else { keepsWorkspaces = false; return false }
            RestoreOnLaunch.clear(in: defaults)
            setup.restoreOnLaunch = .off
            defaults?.set(true, forKey: Self.keepKey)
        } else {
            guard store.save([]) else { return false }
            defaults?.removeObject(forKey: Self.keepKey)
            defaults?.removeObject(forKey: Self.setupLaunchKey)
            RestoreOnLaunch.clear(in: defaults)
            setup.restoreOnLaunch = .off
            setup.update([])
            setupModes.removeAll()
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

    private func cancel() {
        launchReview.cancel()
        closeWindowMenu()
        dialog?.finish(.cancel)
        captureTask?.cancel()
        captureTask = nil
        changedWindows.removeAll()
        opening?.cancel()
        opening = nil
        cancelPicker()
        pauseDock()
    }

    /// Retire the held gesture without also closing an unrelated dialog.
    private func cancelPicker() {
        picker?.cancel()
        option?.cancel()
        // A waiting press has no picker yet, and its release must still arrive.
        if commandWait == nil { command?.cancel() }
    }

    private func disableShortcuts() {
        trigger = .off
        commandRetry?.cancel()
        commandRetry = nil
        endCommandWait()
        option?.stop()
        command?.stop()
        option = nil
        command = nil
        if pickerInput == .held { picker?.cancel() }
    }

    func shortcutConflict(_ choice: Trigger) -> Bool { shortcutConflictDetail(choice) != nil }

    /// Name what uses the chosen keys, so the user knows what to change.
    /// `choosing`: a new choice also leaves the keys of layouts that are off now.
    private func shortcutConflictDetail(_ choice: Trigger, choosing: Bool = false) -> String? {
        let config = model.configuration
        guard config.keyboardShortcutsEnabled else { return "BetterTile shortcuts are off. Turn them on in Shortcuts." }
        let actions = model.savedLayoutActions
        let saved = choosing ? actions.store.values : actions.activeSettings
        for key in choice.keys {
            if choice == .option {
                if let conflict = SavedLayoutShortcutPolicy.conflict(key, configuration: config, layouts: saved) { return conflict }
                continue
            }
            // The explicit replacement is the one exception to the system reservation.
            if let binding = config.shortcuts.first(where: { $0.shortcut.map { SavedLayoutShortcutPolicy.same($0, key) } == true }) {
                return "Conflicts with \(binding.action.title). Choose another shortcut."
            }
            if saved.values.contains(where: { $0.shortcut.map { SavedLayoutShortcutPolicy.same($0, key) } == true }) {
                return "Conflicts with a Saved Layout. Choose another shortcut."
            }
            let wheel = config.layoutWheel.triggers
            if config.layoutWheel.isEnabled, wheel.keyboardEnabled, wheel.keyboard == .modifiers,
               key.modifiers.isSuperset(of: wheel.modifiers) {
                return "Conflicts with the Layout Wheel trigger. Choose another shortcut."
            }
        }
        return nil
    }

    func selectTrigger(_ choice: Trigger, interactive: Bool = true) {
        disableShortcuts()
        switching.shortcutFailure = nil
        guard choice != .off else { return }
        guard canStart(choice), !shortcutConflict(choice) else {
            if interactive { explain("Check Accessibility and turn on BetterTile shortcuts. Choose a shortcut that’s free.") }
            return
        }
        switch choice {
        case .off: return
        case .option:
            let shortcut = makeOptionShortcut { [weak self] event in
                guard let self, trigger == .option else { return }
                switch event {
                case let .step(reverse): step(reverse: reverse)
                case .release: release(since: option?.releaseInputSince)
                case .cancel: if pickerInput != .inactive { picker?.cancel() }
                }
            }
            if shortcut.start() { option = shortcut; trigger = choice }
        case .command:
            let shortcut = makeCommandShortcut { [weak self] event in
                guard let self, trigger == .command else { return }
                receiveCommand(event, since: command?.releaseInputSince)
            }
            shortcut.onInterruption = { [weak self] in
                guard let self, trigger == .command else { return }
                disableShortcuts()
                switching.shortcutFailure = "macOS is handling Command-Tab. BetterTile will try to resume Window Switcher."
                retryCommand()
            }
            shortcut.isPaused = pausesCommand
            if shortcut.start() { command = shortcut; trigger = choice }
        }
        if trigger == .off { switching.shortcutFailure = Self.shortcutInUse }
        if interactive, trigger == .off { explain("The shortcut is unavailable. Check Accessibility and other window switchers.") }
    }

    private static let shortcutInUse = "That shortcut is in use. Check other window switchers or choose a different shortcut."

    private func receiveCommand(_ event: CommandTabShortcut.Event, since: TimeInterval?) {
        if commandWait != nil {
            guard !commandWaitExpired else { return }
            if event == .cancel { endCommandWait() } else { waitingInput.append((event, since)) }
            return
        }
        switch event {
        case let .step(reverse): step(reverse: reverse)
        case .release: release(since: since)
        case .keyEquivalent: handOffKeyEquivalent()
        case .cancel: if pickerInput != .inactive { picker?.cancel() }
        }
    }

    /// A dialog, a menu or a held window leaves new presses with macOS. A
    /// desktop visit ends by itself, so a press during one waits.
    private var pausesCommand: Bool {
        commandWaitExpired || (suspended && navigation == nil) || model.isPointerHoldingWindow
    }
    func updateCommandPause() { command?.isPaused = pausesCommand }

    private func waitForDesktop(_ steps: [Bool]) {
        waitingInput = steps.map { (.step(reverse: $0), nil) }
        let deadline = model.clock.now + .seconds(2)
        commandWait = Task { [weak self, clock = model.clock] in
            while !Task.isCancelled, let delay = self?.continueCommandWait(until: deadline) {
                do { try await clock.sleep(for: delay) } catch { return }
            }
        }
    }

    /// Nil when the wait is over.
    private func continueCommandWait(until deadline: ContinuousClock.Instant) -> Duration? {
        if model.workspaceAvailable, !suspended {
            let input = waitingInput
            waitingInput = []
            commandWaitExpired = false
            // Not cancelled: the visit below runs in this task and checks for that.
            commandWait = nil
            for (event, since) in input { receiveCommand(event, since: since) }
            return nil
        }
        if !commandWaitExpired, model.clock.now >= deadline {
            commandWaitExpired = true
            waitingInput = []
            command?.cancel()
            report("Window Switcher could not open because the desktop is still changing. macOS handles Command-Tab until it settles.",
                   title: "Window Switcher isn’t ready", detail: "macOS handles Command-Tab until the desktop settles.")
        }
        return .milliseconds(commandWaitExpired ? 250 : 20)
    }

    private func endCommandWait() {
        commandWait?.cancel()
        commandWait = nil
        waitingInput = []
        commandWaitExpired = false
    }

    /// A desktop change closes the picker of a held Command-Tab. Open it
    /// again on the new desktop with the same presses.
    private func waitWithHeldCommand() {
        guard trigger == .command, pickerInput == .held, commandWait == nil, let picker else { return }
        // Inactive input keeps the gesture alive when its picker closes.
        pickerInput = .inactive
        picker.cancel()
        // A held Tab must not queue steps while no picker shows them.
        command?.endBrowsing()
        waitForDesktop(heldSteps)
    }

    /// A system-wide shortcut can take the key before it reaches our panel.
    /// Let Find or a click take over, then dismiss an unclaimed picker.
    private func handOffKeyEquivalent() {
        guard pickerInput == .held, let picker else { return }
        pickerInput = .inactive
        guard pickerDelay == nil else { picker.cancel(); return }
        pickerDelay = Task { [weak picker, clock = model.clock] in
            do { try await clock.sleep(for: .milliseconds(250)) } catch { return }
            if !Task.isCancelled { picker?.cancel() }
        }
    }

    private func step(reverse: Bool) {
        // Changes to shortcuts or layout bindings already invalidate a held gesture.
        if pickerInput != .held, shortcutConflict(trigger) { disableShortcuts(); return }
        guard !secureInputEnabled() else { cancelPicker(); return }
        guard model.workspaceAvailable, !suspended else {
            guard trigger == .command, picker == nil else { cancelPicker(); return }
            // Without access the keys belong to macOS until access returns.
            guard model.hasAccessibilityPermission else { disableShortcuts(); return }
            waitForDesktop([reverse])
            return
        }
        if let picker, pickerInput != .inactive {
            // A registered shortcut can consume Tab before the panel sees it.
            panels.resumeCycling(holding: trigger == .command ? .command : .option)
            picker.move(reverse ? .reverse : .forward, pointer: NSEvent.mouseLocation)
            heldSteps.append(reverse)
            presentHeldPicker?()
            if pickerInput == .interactive { command?.beginBrowsing() }
        } else {
            heldSteps = [reverse]
            beginPicker(held: true, reverse: reverse)
        }
    }

    private func release(since: TimeInterval?) {
        finishRelease(since: since)
    }

    private func finishRelease(since: TimeInterval?) {
        WorkspaceVisitCheck.trace("ReleaseOnMainActor")
        guard !suspended, !secureInputEnabled(), model.workspaceAvailable else { cancelPicker(); return }
        guard pickerInput == .held else { return }
        // This release already ended the chord. Keep a queued new press.
        pickerInput = .inactive
        // Never substitute delivery time for an unreadable or stale release.
        guard let since, since.isFinite, since >= 0, since <= ProcessInfo.processInfo.systemUptime,
              visitInputIsQuiet(since) else { picker?.cancel(); return }
        WorkspaceVisitCheck.trace("CommitPicker")
        picker?.commit(since: since)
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
        forgetKeptDesktop()
        guard !suspended, !secureInputEnabled() else { cancel(); return }
        let revealAt = model.clock.now + .milliseconds(95)
        cancelVisit()
        picker?.cancel()
        // The picker replaces an open drawer or preview. The bar stays and
        // only refuses actions until the picker closes.
        closeDrawer(animated: false)
        guard let source = model.observeWorkspace(includeRemote: switching.remote) else {
            if held {
                report("Window Switcher could not read the open windows. Try again.",
                       title: "Couldn’t read the open windows", detail: "Try again.")
                NSSound.beep()
            } else { explain("Wait for the desktop to settle and check Accessibility.") }
            return
        }
        bindings.reconcile(source.desktop)
        // A quick tap never draws a row. Keep the same verified order and
        // resolve names and icons only if the picker actually opens.
        let initial = switchingRows(source, loadMetadata: !held)
        let candidates = initial.rows
        pickerInput = held ? .held : .interactive
        let session = WindowSwitcherSession(rows: candidates, focusedID: source.focusedID,
                                           direction: reverse ? .reverse : .forward) { [weak self] id, since in
            guard let self else { return }
            let started = since ?? ProcessInfo.processInfo.systemUptime
            pickerDelay?.cancel()
            pickerDelay = nil
            presentHeldPicker = nil
            refreshPicker = nil
            openPickerMenu = nil
            picker = nil
            closeWindowMenu()
            let retireHold = pickerInput != .inactive
            pickerInput = .inactive
            // A click or Return can finish before Tab goes up. Retire
            // repeats before they can open another picker on the old chord.
            if retireHold {
                option?.cancel()
                command?.cancel()
            }
            clearThumbnails()
            panels.hideSwitcher()
            WorkspaceVisitCheck.trace("PickerClosed")
            schedulePendingCapture()
            if let id { choose(id, from: source, started: started) }
            else { WorkspaceVisitCheck.trace("PickerCancelled") }
        }
        picker = session
        // The panel opens 95 ms after the press. Use that time for its
        // pictures. A quick tap closes this session before anything shows.
        if held { prepareSwitcherPictures(source, rows: candidates, selected: session.selection?.index) }
        let show = { [weak self, weak session] in
            guard let self, let session, picker === session else { return }
            presentHeldPicker = nil
            pickerDelay?.cancel()
            pickerDelay = nil
            guard model.workspaceAvailable, !suspended, !secureInputEnabled() else { session.cancel(); return }
            let focused = source.windows.first { $0.id == source.focusedID }?.displayID
            let request = WorkspacePanels.AreaRequest(focused: focused, preference: switching.switcherDisplay)
            guard let area = panels.switcherArea(request), !area.isEmpty else { session.cancel(); return }
            let data = held ? switchingRows(source) : initial
            if held { session.updateRows(data.rows) }
            session.beginBrowsing(pointer: NSEvent.mouseLocation)
            if thumbnails?.closed != false { thumbnails = makeThumbnails(source, data.rows, false) }
            let closeOrMinimize: (WindowSwitcherAction, WindowID) -> Void = { [weak self, weak session] action, id in
                guard let self, let session, picker === session else { return }
                panels.afterOptionRelease { [weak self, weak session] in
                    guard let self, let session, picker === session else { return }
                    guard !suspended, !secureInputEnabled() else { cancelPicker(); return }
                    guard !NSEvent.modifierFlags.contains(.option), session.dismissForWindowAction(id) else {
                        NSSound.beep()
                        return
                    }
                    // Leave the application free to show a save sheet or minimize.
                    if !model.performSwitcherAction(action, on: id, from: source) { NSSound.beep() }
                }
            }
            let openMenu: (WindowID) -> Void = { [weak self, weak session] id in
                guard let self, let session, picker === session,
                      let row = data.rows.first(where: { $0.id == id }) else { return }
                showWindowMenu(row, from: source) { [weak self, weak session] choice in
                    guard let self, let session, picker === session else { return }
                    switch choice {
                    case .focus: session.choose(id)
                    case let .window(action): closeOrMinimize(action, id)
                    case .place, .application:
                        cancelPicker()
                        finishWindowMenu(choice, on: id, from: source)
                    }
                }
            }
            openPickerMenu = openMenu
            let content = WindowSwitcherView(session: session, appearance: model.configuration.overlayAppearance,
                style: switching.switcherStyle, sizing: switching.switcherSize,
                availableWidth: area.width, availableHeight: area.height,
                thumbnails: thumbnails, otherWindows: { [weak self] in
                    self?.showPanelMenu(.switcher, from: source)
                }, windowAction: closeOrMinimize, windowMenu: openMenu, icon: { data.icons[$0] })
            // A second press or another display can change what is in view.
            let opening = content.layout.opening(data.rows, selected: session.selection?.index).map(\.id)
            thumbnails?.keep(only: opening)
            thumbnails?.prepare(opening)
            let takeOver = { [weak self, weak session] in
                guard let self, let session, picker === session else { return }
                pickerDelay?.cancel()
                pickerDelay = nil
                if pickerInput == .held {
                    // Ignore the synchronous cancellation of the original hold.
                    // A later Escape still closes this interactive session.
                    pickerInput = .inactive
                    option?.cancel()
                    command?.cancel()
                }
                pickerInput = .interactive
            }
            // A view change draws again after a click ended the hold.
            let holds = pickerInput == .held
            let modifier: NSEvent.ModifierFlags = holds ? (trigger == .command ? .command : .option) : []
            panels.showSwitcher(content: AnyView(content), preferredSize: content.layout.size, in: area,
                                heldModifier: modifier, onTakeover: holds ? takeOver : nil,
                                onCancel: { [weak self, weak session] in
                                    guard let self, let session, picker === session else { return }
                                    cancelPicker()
                                })
            if pickerInput == .held, picker === session { command?.beginBrowsing() }
        }
        refreshPicker = show
        if held {
            // One quick tap can commit without a panel. A second Tab is an
            // explicit request to browse, even while the first timer is pending.
            presentHeldPicker = show
            pickerDelay = Task { [weak self, weak session, clock = model.clock] in
                do { try await clock.sleep(until: revealAt, tolerance: nil) } catch { return }
                guard !Task.isCancelled, let self, let session, picker === session else { return }
                pickerDelay = nil
                guard option?.isReleasePending != true else { return }
                presentHeldPicker?()
            }
        } else { show() }
    }

    private func prepareSwitcherPictures(_ source: WorkspaceObservation, rows: [WindowSwitcherRow], selected: Int?) {
        thumbnails = makeThumbnails(source, rows, false)
        let focused = source.windows.first { $0.id == source.focusedID }?.displayID
        guard let thumbnails, let area = panels.switcherArea(.init(focused: focused, preference: switching.switcherDisplay))
        else { return }
        let layout = WindowSwitcherLayout(style: switching.switcherStyle, count: rows.count, pictures: true,
                                          availableWidth: area.width, availableHeight: area.height, sizing: switching.switcherSize)
        thumbnails.prepare(layout.opening(rows, selected: selected).map(\.id))
    }

    /// Which panel a menu belongs to. The panel stays open behind its menu.
    enum MenuOwner: Equatable {
        case switcher, preview(app: String), drawer

        var settings: SettingsDestination {
            switch self {
            case .switcher: .windowSwitcher
            case .preview: .windowPreviews
            case .drawer: .desktopBar
            }
        }
    }

    /// Run one menu. End tracking before acting on a window or opening Settings. A
    /// desktop change, Quit or a lock can cancel tracking synchronously.
    /// - Returns: Whether the choice may still act.
    private func track(_ menu: NSMenu, at anchor: NSPoint, generation: Int) -> Bool {
        if case .preview = interaction { previewMenuIsOpen = true }
        defer { previewMenuIsOpen = false }
        windowMenu = menu
        suspended = true
        presentWindowMenu(menu, anchor)
        suspended = false
        guard windowMenu === menu else { return false }
        windowMenu = nil
        return !secureInputEnabled() && model.isWorkspaceCurrent(generation)
    }

    private func canOpenMenu(_ source: WorkspaceObservation) -> Bool {
        dialog == nil && opening == nil && !suspended && !secureInputEnabled() && model.isWorkspaceCurrent(source.generation)
    }

    /// The panel's own menu: windows it does not list, how it looks, and its Settings page.
    func showPanelMenu(_ owner: MenuOwner, from source: WorkspaceObservation) {
        guard canOpenMenu(source) else { return }
        // Open just below the pointer, so the menu hangs from the button that was clicked.
        let pointer = NSEvent.mouseLocation
        let anchor = NSPoint(x: pointer.x - 14, y: pointer.y - 16)
        // The list drawer has no room behind a menu. It gives way, as before.
        if owner == .drawer { closeDrawer() }
        let menu = NSMenu(title: "More")
        var act: (() -> Void)?
        var app: String?
        if case let .preview(shown) = owner { app = shown }
        let windows = model.otherWindows(from: source, app: app, includeRemote: switching.remote)
        WindowPanelMenu.addOther(OtherWindow.labels(windows, displayName: panelDisplayName()), to: menu) { [weak self] index in
            act = {
                guard let self else { return }
                self.closePanel(owner)
                self.chooseOtherWindow(windows[index], generation: source.generation)
            }
        }
        if !windows.isEmpty { menu.addItem(.separator()) }
        switch owner {
        case .switcher:
            for (style, title, symbol) in [(WindowSwitcherStyle.grid, "Show as Grid", "square.grid.2x2"), (.list, "Show as List", "list.bullet")] {
                menu.addItem(WindowPanelMenu.option(title, symbol: symbol, on: switching.switcherStyle == style) { [weak self] in
                    act = { self?.setSwitcherStyle(style); self?.refreshPicker?() }
                })
            }
            menu.addItem(WindowPanelMenu.sizes("Size", current: switching.switcherSize) { [weak self] size in
                act = { self?.setSwitcherSize(size); self?.refreshPicker?() }
            })
            menu.addItem(.separator())
            menu.addItem(WindowPanelMenu.option("Show Other Desktops", on: switching.remote) { [weak self] in
                act = {
                    guard let self else { return }
                    self.setIncludeOtherDesktops(!self.switching.remote)
                    self.beginPicker()
                }
            })
        case .preview:
            for (style, title) in [(DockWindowPreviewLayout.Style.regular, "Show Titles"), (.compact, "Pictures Only")] {
                menu.addItem(WindowPanelMenu.option(title, on: switching.previewStyle == style) { [weak self] in
                    act = { self?.changePreview { $0.setPreviewStyle(style) } }
                })
            }
            menu.addItem(WindowPanelMenu.sizes("Size", current: switching.previewSize) { [weak self] size in
                act = { self?.changePreview { $0.setPreviewSize(size) } }
            })
        case .drawer: break
        }
        if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        let page = owner.settings
        menu.addItem(WorkspaceMenuItem(title: page.rawValue + " Settings…") { [weak self] in
            act = {
                guard let self else { return }
                self.closePanel(owner)
                self.model.requestedSettingsDestination = page
                self.model.openSettings()
            }
        })
        guard track(menu, at: anchor, generation: source.generation) else { return }
        act?()
    }

    private func closePanel(_ owner: MenuOwner) {
        if owner == .switcher { cancelPicker() } else { closeDrawer() }
    }

    /// The menu of one window. `perform` gets the choice after tracking ends.
    private func showWindowMenu(_ row: WindowSwitcherRow, from source: WorkspaceObservation,
                                perform: @escaping (WindowMenuChoice) -> Void) {
        guard canOpenMenu(source), let window = source.inventory.rows.first(where: { $0.id == row.id }) else { return }
        var choice: WindowMenuChoice?
        let menu = WindowMenu(app: row.appName, title: row.title, canCloseOrMinimize: row.canCloseOrMinimize,
            canPlace: row.canCloseOrMinimize && window.location == .visible
                && model.configuration.applicationRules.rule(for: window.bundleIdentifier).allowsDirectPlacement,
            hasOtherDisplay: model.workspaceDisplays().count > 1,
            canControlApplication: window.processIdentifier != getpid(),
            canQuit: WindowApplicationAction.quit.isAllowed(for: window.bundleIdentifier)).make { choice = $0 }
        guard track(menu, at: NSEvent.mouseLocation, generation: source.generation), let choice else { return }
        perform(choice)
    }

    private func finishWindowMenu(_ choice: WindowMenuChoice, on id: WindowID, from source: WorkspaceObservation) {
        let done = switch choice {
        case let .place(action): model.placeWorkspaceWindow(action, id: id, from: source)
        case let .application(action): model.performApplicationAction(action, on: id, from: source)
        case .focus, .window: true
        }
        if !done {
            report("The window or desktop changed. Open the window menu again.", title: "The window or desktop changed",
                   detail: "Open the window menu again.", on: source.inventory.rows.first { $0.id == id }?.displayID)
            NSSound.beep()
        }
    }

    private static let unavailable = "Check Accessibility and wait for the desktop to settle."

    /// Show an outcome where the user acted. `status` keeps the whole text
    /// for the Settings pages, which draw the status line.
    private func report(_ status: String, title: String, detail: String? = nil,
                        kind: ResultPillFeedback.Kind = .failure, on display: DisplayID? = nil) {
        model.statusMessage = status
        model.presentActionResult(succeeded: kind == .success, feedback: kind == .failure
            ? .failure(title: title, detail: detail)
            : .layoutResult(title: title, detail: detail, kind: kind, actions: []),
            displayID: display ?? model.workspaceDesktop()?.0.displayID)
    }

    private func reportChangedWindow(on display: DisplayID?) {
        report("The window or desktop changed. Open the window menu again.", title: "The window or desktop changed",
               detail: "Open the window menu again.", on: display)
    }

    private func chooseOtherWindow(_ choice: OtherWindow, generation: Int) {
        let started = ProcessInfo.processInfo.systemUptime
        if case let .fullScreen(window, _, _) = choice {
            cancelVisit()
            visit = Task { [weak self] in
                guard let self else { return }
                defer { if !Task.isCancelled { visit = nil } }
                @MainActor func requested() -> Bool {
                    !Task.isCancelled && !suspended && picker == nil && navigation == nil
                        && WindowCoordinator.noWorkspaceInput(since: started)
                }
                let reached = await model.restoreOtherWindow(choice, generation: generation, focusIfRequested: requested)
                if !reached, requested() { reportUnavailable(on: window.displayID, window: true) }
            }
            return
        }
        if case let .minimized(_, target, _, .some) = choice {
            guard let origin = model.restoreVisitOrigin(choice, generation: generation) else {
                reportChangedWindow(on: target.displayID)
                return
            }
            navigate(from: origin, to: target.spaceID, started: started) { runtime, arrival in
                guard let arrived = runtime.model.minimizedAfterVisit(choice, arrival: arrival) else {
                    runtime.reportChangedWindow(on: target.displayID)
                    return
                }
                runtime.restore(arrived, generation: arrival.generation, focusSince: arrival.inputSince)
            }
            return
        }
        restore(choice, generation: generation, focusSince: started)
    }

    private func restore(_ choice: OtherWindow, generation: Int, focusSince: TimeInterval) {
        let requested: @MainActor () -> Bool = { [weak self] in
            guard let self, picker == nil, !suspended else { return false }
            return WindowCoordinator.noWorkspaceInput(since: focusSince)
        }
        opening = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { opening = nil } }
            guard !secureInputEnabled(), !suspended else { return }
            let restored = await model.restoreOtherWindow(choice, generation: generation, focusIfRequested: requested)
            guard requested() else { return }
            if !restored, !Task.isCancelled, model.isWorkspaceCurrent(generation) {
                report("Couldn’t restore this window or app. Open the window menu again.",
                       title: "Couldn’t restore this window or app", detail: "Open the window menu again.")
            }
        }
    }

    private func cancelVisit() {
        // A Tabbed placement can outlive its selection task. Revoke the
        // visit before that placement can ask for focus again.
        visitGeneration &+= 1
        model.pendingWorkspaceVisit = nil
        keyActivation = nil
        forgetKeptDesktop()
        interruptedVisit?.cancel()
        (interruptedVisit, stopsNextPress) = (nil, false)
        visit?.cancel()
        visit = nil
    }

    /// The modifier keys of a second shortcut end a visit before the shortcut
    /// itself arrives. The mark lets that shortcut stop the visit and start no
    /// new move. It lasts until the keys are up or the desktop settles after
    /// `generation`. A desktop on the way to `target` does not end it. A move
    /// that macOS already began at `moved` then gets time to arrive, because a
    /// scroll or a key press does not stop it. Without an arrival, it says so.
    private func markInterruptedVisit(since generation: Int?, to target: SavedLayoutDesktop? = nil,
                                      moved: ContinuousClock.Instant? = nil, fromKeys: Bool = true) {
        guard !hasSettled(since: generation), !(target.map { model.workspaceAvailable && isVisible($0) } ?? false) else { return }
        let clock = model.clock, deadline = clock.now + CommandCenter.releaseLimit
        stopsNextPress = fromKeys
        interruptedVisit = Task { [weak self] in
            // A release reaches the wheel a moment after the key is up.
            var wereUp = false
            while !Task.isCancelled, clock.now < deadline, let self, stopsNextPress,
                  !(hasSettled(since: generation) && target.map(isVisible) != false) {
                let areUp = model.commands.inputIsUp
                if areUp, wereUp { break }
                wereUp = areUp
                try? await clock.sleep(for: .milliseconds(20))
            }
            if !Task.isCancelled { self?.stopsNextPress = false }
            while !Task.isCancelled, let self, let target, let moved, clock.now < moved + Self.arrivalLimit,
                  !hasSettled(since: generation), !isVisible(target) {
                try? await clock.sleep(for: .milliseconds(50))
            }
            guard !Task.isCancelled, let self else { return }
            interruptedVisit = nil
            // A dialog, a setup run, another desktop click or a swipe to
            // another desktop is newer work.
            guard let target, !suspended, keptDesktop == nil else { return }
            let current = visibleDesktop(on: target.displayID)
            if current != target.spaceID, current.map(visitPlaces.contains) != false { reportUnavailable(on: target.displayID) }
        }
    }

    private func hasSettled(since generation: Int?) -> Bool {
        model.workspaceAvailable && model.workspaceGeneration != generation
    }

    private func isVisible(_ desktop: SavedLayoutDesktop) -> Bool {
        visibleDesktop(on: desktop.displayID) == desktop.spaceID
    }

    private func visibleDesktop(on display: DisplayID) -> NativeSpaceID? {
        (model.settlingDesktopTopology() ?? model.workspaceDesktop(on: display)?.1)?.currentSpace(on: display)
    }

    private func choose(_ id: WindowID, from source: WorkspaceObservation,
                        started: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        cancelVisit()
        let stillRequested: @MainActor () -> Bool = { [weak self, generation = visitGeneration] in
            guard let self, generation == self.visitGeneration else { return false }
            return !self.suspended && !Task.isCancelled && !self.secureInputEnabled() && self.visitInputIsQuiet(started)
        }
        closeDrawer()
        if let row = source.inventory.rows.first(where: { $0.id == id }), row.location == .remote {
            switch model.requestWorkspaceVisit(id, from: source, stillRequested: stillRequested) {
            case let .activated(verified):
                awaitWindow(id, from: verified, started: started, navigated: false)
            case .unavailable:
                if stillRequested() { reportUnavailable(on: row.displayID) }
            case let .navigate(origin, space, afterActivation):
                visitWindow(id, from: source, origin: origin, space: space, started: started,
                            afterActivation: afterActivation)
            }
        } else if !model.focusWorkspaceWindow(id, from: source, localPick: true, stillRequested: stillRequested),
                  stillRequested() {
            report("The selected window is no longer available. Open the switcher again.",
                   title: "That window is no longer available", detail: "Open the switcher again.",
                   on: source.inventory.rows.first { $0.id == id }?.displayID)
            NSSound.beep()
        }
    }

    private func visitWindow(_ id: WindowID, from source: WorkspaceObservation, origin: SavedLayoutDesktop,
                             space: NativeSpaceID, started: TimeInterval, afterActivation: Bool) {
        navigate(from: origin, to: space, started: started, choice: (id, source), afterActivation: afterActivation) { runtime, arrival in
            guard arrival.desktop.spaceID == space, arrival.desktop.displayID == origin.displayID else { return }
            runtime.awaitWindow(id, from: source, started: arrival.inputSince, navigated: true,
                                arrivalGeneration: arrival.generation)
        }
    }

    /// An accepted activation may stay on the current desktop. After a short
    /// grace period, make at most one verified visit. User input retires the
    /// request, including the final focus check after a desktop change.
    private func awaitWindow(_ id: WindowID, from source: WorkspaceObservation,
                             started: TimeInterval, navigated: Bool, arrivalGeneration: Int? = nil) {
        guard let row = source.inventory.rows.first(where: { $0.id == id }) else { return }
        let check = WorkspaceVisitCheck(process: row.processIdentifier)
        model.pendingWorkspaceVisit = check
        let fromKeys = startsFromKeys && !navigated
        if fromKeys { keyActivation = check }
        let clock = model.clock
        let start = clock.now
        visit = Task { [weak self] in
            defer { if !Task.isCancelled { self?.visit = nil } }
            let deadline = start + .seconds(2)
            var fallback: ContinuousClock.Instant? = navigated ? nil : start + .milliseconds(500)
            var delay = Duration.milliseconds(50)
            var reachedTarget = false
            defer {
                if let self, self.model.pendingWorkspaceVisit === check { self.model.pendingWorkspaceVisit = nil }
                if let self, self.keyActivation === check { self.keyActivation = nil }
            }
            while let self {
                @MainActor func requested() -> Bool {
                    !Task.isCancelled && !self.suspended && !self.secureInputEnabled()
                        && self.model.pendingWorkspaceVisit === check && self.visitInputIsQuiet(started)
                }
                guard requested() else {
                    if keyActivation === check { markInterruptedVisit(since: source.generation) }
                    return
                }
                guard clock.now < deadline else {
                    if reachedTarget {
                        // We reached the right desktop and window. Leave the
                        // user in control without another raise or a failed visit.
                        model.warnUnconfirmedFocus(on: id, display: row.displayID)
                    } else {
                        reportUnavailable(on: row.displayID, window: true)
                    }
                    return
                }
                let status = model.verifyWorkspaceVisit(id, from: source, navigated: navigated,
                    arrivalGeneration: arrivalGeneration, check: check) {
                    requested() && clock.now < deadline
                }
                switch status {
                case .arrived: return
                case .cancelled:
                    if keyActivation === check {
                        markInterruptedVisit(since: source.generation)
                    } else if requested(), model.isWorkspaceCurrent(arrivalGeneration ?? source.generation + 1) {
                        // The desktop is here, but the window closed or refused.
                        reportUnavailable(on: row.displayID, window: true)
                    }
                    return
                case .confirmingFocus: reachedTarget = true
                case .waiting: break
                }
                guard requested() else { continue }
                // Events can wake this task many times. Only elapsed time
                // permits the one fallback, and only on the original desktop.
                if let due = fallback, clock.now >= due {
                    fallback = nil
                    if model.isWorkspaceCurrent(source.generation),
                       case let .navigate(origin, space, true) = model.requestWorkspaceVisit(
                           id, from: source, afterActivation: true, stillRequested: requested
                       ), requested() {
                        WorkspaceVisitCheck.trace("VerifiedFallback")
                        startsFromKeys = fromKeys
                        visitWindow(id, from: source, origin: origin, space: space, started: started, afterActivation: true)
                        startsFromKeys = false
                        return
                    }
                }
                if model.isWorkspaceCurrent(arrivalGeneration ?? source.generation + 1) {
                    fallback = nil
                    // The desktop is here. Only the focus check is left.
                    if keyActivation === check { keyActivation = nil }
                    delay = min(delay * 2, .milliseconds(400))
                }
                let next = min(deadline, fallback ?? deadline, clock.now + delay)
                await check.wait(until: next, clock: clock)
            }
        }
    }

    static func orderNotice(privateAPIsOff: Bool = UserDefaults.standard.bool(forKey: "disablePrivateAPIs")) -> String {
        privateAPIsOff ? "Numbers and Miniatures are unavailable while private APIs are off."
            : "Numbers and Miniatures need a verified desktop order. BetterTile will check again automatically."
    }

    static let desktopVisitAdvice =
        "This Mac needs a reachable window on the destination. Switch to an empty desktop manually."

    private func reportUnavailable(on display: DisplayID, window: Bool = false) {
        let message = window ? "Couldn’t reach that window" : "Couldn’t verify the desktop switch"
        let detail = window ? "Check that the window is still open on that desktop." : Self.desktopVisitAdvice
        model.statusMessage = message + ". " + detail
        model.presentActionResult(succeeded: false, feedback: .failure(title: message, detail: detail), displayID: display)
    }

    /// Use the original recency order. If the selected member has since
    /// disappeared, the final focus check cancels without choosing a neighbor.
    @discardableResult func focusVisibleDesktop(_ target: SavedLayoutDesktop, from source: WorkspaceObservation,
                                                members: Set<WindowID>? = nil) -> Bool {
        guard !suspended, !secureInputEnabled(), model.isWorkspaceCurrent(source.generation),
              source.desktop?.currentSpace(on: target.displayID) == target.spaceID,
              let row = source.inventory.rows.first(where: {
                  $0.displayID == target.displayID && $0.spaces == [target.spaceID] && $0.location == .visible
                      && !$0.isHiddenTab && !$0.isHidden && !$0.isMinimized && !$0.isFullScreen
                      && members?.contains($0.id) != false
              }) else { return false }
        return model.focusWorkspaceWindow(row.id, from: source)
    }

    private func openWorkspace(_ entry: WorkspaceCatalog.Entry) {
        guard let target = bindings.desktop(for: entry.id) else { return }
        guard let source = model.observeWorkspace() else { reportUnavailable(on: target.displayID); return }
        if source.desktop?.currentSpace(on: target.displayID) == target.spaceID {
            if !focusVisibleDesktop(target, from: source) {
                report("That desktop is visible, but no window could be focused.", title: "No window could be focused",
                       detail: "That desktop is already visible.", kind: .warning, on: target.displayID)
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
        choice: BetterTileModel.WindowChoice? = nil, afterActivation: Bool = false,
        completion: @escaping (WorkspaceRuntime, BetterTileModel.WorkspaceArrival) -> Void = { _, _ in }
    ) {
        guard navigation == nil, !suspended else { return }
        cancelVisit()
        cancel()
        suspended = true
        travelling = target.map { SavedLayoutDesktop(displayID: origin.displayID, spaceID: $0) }
        visitPlaces = [origin.spaceID, target ?? origin.spaceID]
        ignoreRestingPointer()
        if let main = readScreens().first { followDesktopChange(main: main) }
        let fromKeys = startsFromKeys
        navigation = Task { [weak self] in
            guard let self else { return }
            defer { navigation = nil; suspended = false; travelling = nil }
            let clock = model.clock, began = clock.now
            let result: BetterTileModel.WorkspaceArrival?
            if let target {
                result = await model.navigateWorkspace(from: origin, to: target, started: started, choice: choice,
                    afterActivation: afterActivation, inputIsQuiet: visitInputIsQuiet)
            } else {
                result = await model.createWorkspaceDesktop(from: origin, started: started)
            }
            guard !Task.isCancelled else { return }
            guard let result else {
                if target == nil {
                    report("Check Mission Control before adding another desktop. BetterTile could not verify creation.",
                           title: "Couldn’t confirm a new desktop", detail: "Check Mission Control before you add another one.",
                           on: origin.displayID)
                    NSSound.beep()
                } else if let target {
                    // Input can end a visit while the app still brings the desktop.
                    let moved = visitInputIsQuiet(started) ? nil : began
                    guard fromKeys || moved != nil else { return reportUnavailable(on: origin.displayID) }
                    // The arrival can be settling already.
                    markInterruptedVisit(since: model.workspaceAvailable ? model.workspaceGeneration : nil,
                                         to: .init(displayID: origin.displayID, spaceID: target), moved: moved, fromKeys: fromKeys)
                }
                return
            }
            guard target == nil || visitInputIsQuiet(result.inputSince) else { return }
            bindings.reconcile(result.observation)
            completion(self, result)
        }
    }

    private var dialog: WorkspaceDialogPanel?
    /// Tests replace these to answer a question and to start no app.
    lazy var ask: (WorkspacePrompt) -> NSApplication.ModalResponse = { [unowned self] in present($0) }
    lazy var runSetup: (_ saving: Bool, _ revision: Int) -> String? = { [unowned self] saving, revision in
        saving ? saveCurrentSetup(revision: revision, editing: nil) : restoreSetup(revision: revision)
    }
    private weak var windowMenu: NSMenu?
    var presentWindowMenu: (NSMenu, NSPoint) -> Void = { menu, point in
        menu.popUp(positioning: nil, at: point, in: nil)
    }
    var endWindowMenu: (NSMenu) -> Void = { $0.cancelTracking() }

    /// A menu must not outlive its panel. With Option still down, Escape
    /// reaches the switcher and not the menu in front of it.
    private func closeWindowMenu() {
        guard let menu = windowMenu else { return }
        windowMenu = nil
        endWindowMenu(menu)
    }

    var presentDialog: (WorkspaceDialogPanel) -> NSApplication.ModalResponse = { $0.present() }

    @discardableResult
    func present(_ prompt: WorkspacePrompt) -> NSApplication.ModalResponse {
        guard dialog == nil else { return .cancel }
        let previous = suspended
        suspended = true
        pauseDock()
        let panel = prompt.makePanel()
        dialog = panel
        // A Restore can end while the dialog is open. Switching must then return.
        defer { suspended = previous && navigation != nil; dialog = nil }
        return presentDialog(panel)
    }

    func addDesktop(for entry: WorkspaceCatalog.Entry? = nil, display: DisplayID? = nil) {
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
        prompt.nameNote = keepsWorkspaces ? nil : Self.nameNote
        guard ask(prompt) == .alertFirstButtonReturn, prompt.isValid, displayIDs.indices.contains(prompt.selection),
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
        navigate(from: origin, to: nil) { runtime, arrival in
            runtime.finishAddingDesktop(arrival.desktop, observation: arrival.observation, for: entry,
                                        name: prompt.trimmedName, defaultFile: prompt.defaultFile)
        }
    }

    static let linkNote = "This link lasts until you quit. Save Current Setup keeps it."
    static let nameNote = "The name lasts until you quit. Save Current Setup keeps it on this Mac."

    /// Every outcome of Add a Desktop shows a Result pill on that desktop.
    /// The new desktop can be empty, with nothing else to show the result.
    func finishAddingDesktop(_ desktop: SavedLayoutDesktop, observation live: NativeDesktopObservation,
                             for entry: WorkspaceCatalog.Entry?, name: String, defaultFile: String?) {
        func finish(_ title: String, _ detail: String?, _ kind: ResultPillFeedback.Kind = .success) {
            report(title + (detail.map { ". " + $0 } ?? "."), title: title, detail: detail, kind: kind, on: desktop.displayID)
        }
        if let entry {
            guard bindings.rebind(entry.id, to: desktop, observation: live) else {
                finish("Desktop added", "Choose Use This Desktop in Desktop Workspaces to link “\(entry.name)”.", .warning)
                return
            }
            let kept = keepReservation(entry.id, at: desktop, observation: live)
            finish("Linked “\(entry.name)” to the new desktop", kept ? nil : Self.linkNote)
            return
        }
        guard !name.isEmpty else {
            finish("Desktop added", "Choose Name This Desktop to make it a workspace.")
            return
        }
        guard let id = bindings.assign(name: name, to: desktop, observation: live) else {
            finish("Desktop added", "Choose Name This Desktop to finish.", .warning)
            return
        }
        let savedDefault = bindings.setDefault(defaultFile, for: id, library: Set(model.savedLayoutActions.entries.map(\.file)))
        // A name in the workspaces file needs its position too, or the next
        // launch cannot find its desktop.
        if keepsWorkspaces, let slot = position(for: desktop, in: DesktopNavigation(live, display: desktop.displayID)),
           !reservations.values.contains(slot) { reservations[id] = slot }
        guard saveWorkspaces() else {
            reservations[id] = nil
            finish("Created “\(name)”, but couldn’t save it", store?.problem ?? "It lasts until you quit.", .warning)
            return
        }
        if !savedDefault {
            finish("Created “\(name)”", "Its Saved Layout is no longer available. Choose another one.", .warning)
        } else {
            finish("Created “\(name)”", !keepsWorkspaces ? Self.nameNote : reservations[id] == nil ? Self.linkNote : nil)
        }
    }

    @discardableResult
    func reviewLaunch(launchedAtLogin: Bool, arguments: [String] = ProcessInfo.processInfo.arguments,
                      actions: WorkspaceLaunchReview.Actions = .init()) -> Task<Void, Never>? {
        launchReview.start(self, launchedAtLogin: launchedAtLogin, arguments: arguments, actions: actions)
    }

    func cancelLaunchOffer() { launchReview.cancel() }

    var launchNeedsReview: Bool { RestoreOnLaunch.needsReview(in: defaults) }

    private func launchChoiceIsCurrent(_ choice: RestoreOnLaunch, revision: Int) -> Bool {
        keepsWorkspaces && defaults?.bool(forKey: Self.keepKey) == true
            && setup.hasExplicitSave && setup.restoreOnLaunch == choice && setup.revision == revision
            && choice.isStillApproved(in: defaults, saveID: setup.saveID)
    }

    /// The user turned automatic restore on. Say why it did not run, on
    /// screen, because Settings is usually closed at launch.
    func reportSkippedRestore(_ message: String) {
        let prefix = "Restore skipped because "
        let reason = message.hasPrefix(prefix) ? String(message.dropFirst(prefix.count)) : message
        report(message, title: "Restore skipped", detail: reason.prefix(1).uppercased() + reason.dropFirst(), kind: .warning)
    }

    func canAwaitRestoreOnLaunch(_ choice: RestoreOnLaunch, revision: Int) -> Bool {
        guard launchChoiceIsCurrent(choice, revision: revision) else { return false }
        guard !setup.busy, !suspended, navigation == nil, visit == nil, picker == nil,
              opening == nil, dialog == nil, drawerRows == nil, model.canAwaitWorkspaceWindows else {
            // A newer choice or explicit cancellation supersedes the review
            // silently. Explain a skipped automatic restore without a dialog.
            if choice == .last, !Task.isCancelled {
                if !model.hasAccessibilityPermission {
                    reportSkippedRestore("Restore skipped because Accessibility access is off.")
                } else if !model.workspaceAvailable && !model.isStabilizingSpace {
                    reportSkippedRestore("Restore skipped because the desktop was unavailable.")
                } else {
                    reportSkippedRestore("Restore skipped because another action was in progress.")
                }
            }
            return false
        }
        return true
    }

    func canRestoreOnLaunch(_ choice: RestoreOnLaunch, revision: Int) -> Bool {
        canAwaitRestoreOnLaunch(choice, revision: revision) && model.canRememberWorkspaceChanges
    }

    func reviewLoginReminders() {
        guard keepsWorkspaces, bindings.catalog.entries.contains(where: {
            setupModes[$0.id] == nil && (reservations[$0.id] != nil || $0.remindAtSignIn)
        }) else { return }
        loginTask = Task { [weak self] in
            // Only earlier individual reminders need a sign-in check. The
            // full setup already reconnects passively in resumeBindings.
            var previous: [DisplayID: [NativeSpaceID]]?
            for _ in 0..<12 {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard let self, !Task.isCancelled, keepsWorkspaces else { return }
                guard let topology = model.workspaceTopology() else { previous = nil; continue }
                if previous == topology.desktopOrder {
                    await prepareReservedWorkspaces()
                    return
                }
                previous = topology.desktopOrder
            }
            self?.report("Check your displays, then open Workspaces.", title: Self.reconnectFailure,
                         detail: "Check your displays, then open Workspaces.", kind: .warning)
        }
    }

    private static let reconnectFailure = "Couldn’t reconnect your desktops"

    /// Reconnect only desktops that already exist at their reserved
    /// positions. This never adds a desktop, opens Mission Control, visits a
    /// desktop or moves a window. A reservation whose desktop is missing
    /// stays saved. Only Create Desktop, with its own confirmation, adds one.
    /// `chosen` is true for the menu command, which always answers. At
    /// sign-in, success and an unplugged display need no Result pill.
    func prepareReservedWorkspaces(chosen: Bool = false) async {
        guard keepsWorkspaces, !suspended, navigation == nil, picker == nil, opening == nil,
              model.workspaceAvailable, !Task.isCancelled else {
            if chosen, !Task.isCancelled {
                report(Self.unavailable, title: Self.reconnectFailure, detail: Self.unavailable)
            }
            return
        }
        let requested = reservations
        var absent: Set<WorkspaceID> = []
        let screens = model.workspaceDisplays()
        for screen in screens {
            guard let uuid = screen.persistentIdentifier.flatMap(UUID.init(uuidString:)),
                  screens.filter({ $0.persistentIdentifier.flatMap(UUID.init(uuidString:)) == uuid }).count == 1 else { continue }
            let positions = requested.filter { $0.value.display == uuid }.mapValues(\.position)
            guard !positions.isEmpty, let (_, proof) = model.navigationOrigin(on: screen.id) else { continue }
            let present = positions.filter { bindings.desktop(for: $0.key) != nil || $0.value <= proof.order.count }
            absent.formUnion(positions.keys.filter { present[$0] == nil })
            guard !present.isEmpty,
                  let plan = WorkspacePreparation(baseline: proof, positions: present, bindings: bindings),
                  plan.missing.isEmpty, let live = model.workspaceTopology() else { continue }
            // Pair as one unit, or not at all, if the desktops changed meanwhile.
            _ = bindings.finishPreparation(plan, additions: [], observation: live)
        }
        guard !Task.isCancelled else { return }
        dockSchedule.invalidateTopology()
        let remaining = bindings.catalog.entries.filter {
            (requested[$0.id] != nil || $0.remindAtSignIn) && bindings.desktop(for: $0.id) == nil
        }
        let missing = remaining.filter { absent.contains($0.id) }.map { "“\($0.name)”" }
        let connected = Set(screens.compactMap { $0.persistentIdentifier.flatMap(UUID.init(uuidString:)) })
        let disconnected = Set(requested.compactMap { connected.contains($0.value.display) ? nil : $0.key })
        let unlinked = remaining.filter { !absent.contains($0.id) && !disconnected.contains($0.id) }
            .map { "“\($0.name)”" }
        var message: [String] = []
        let unplugged = remaining.contains { disconnected.contains($0.id) }
        if unplugged { message.append("Reconnect the display to use its saved desktops.") }
        if !missing.isEmpty {
            message.append("No desktop was added for " + missing.joined(separator: ", ")
                + ". To add one, choose Create Desktop in Desktop Workspaces.")
        }
        if !unlinked.isEmpty {
            message.append("Choose a desktop in Workspaces for " + unlinked.joined(separator: ", ") + ".")
        }
        let status = message.isEmpty ? "Desktops reconnected." : message.joined(separator: " ")
        // The pill names one next step. The status line has all of them.
        let detail: String?
        if missing.count + unlinked.count > 1 {
            detail = "Choose a desktop for each one in Workspaces."
        } else if let name = missing.first {
            detail = "Choose Create Desktop in Desktop Workspaces to add one for \(name)."
        } else if let name = unlinked.first {
            detail = "Choose a desktop in Workspaces for \(name)."
        } else {
            detail = unplugged ? "Reconnect the display to use its saved desktops." : nil
        }
        if let detail, chosen || !missing.isEmpty || !unlinked.isEmpty {
            report(status, title: "Some workspaces have no desktop", detail: detail, kind: .warning)
        } else if chosen {
            report(status, title: "Desktops reconnected", kind: .success)
        } else { model.statusMessage = status }
    }

    /// An explicit new link moves the saved position of a reserved workspace,
    /// so the next launch reconnects the same desktop. It never adds a
    /// position, and never moves one to a different display. False means
    /// that the link lasts only until the user quits.
    @discardableResult func keepReservation(_ id: WorkspaceID, at desktop: SavedLayoutDesktop,
                                            observation: NativeDesktopObservation) -> Bool {
        guard keepsWorkspaces, let old = reservations[id],
              let slot = position(for: desktop, in: DesktopNavigation(observation, display: desktop.displayID)),
              slot.display == old.display,
              !reservations.contains(where: { $0.key != id && $0.value == slot }) else { return false }
        guard slot != old else { return true }
        reservations[id] = slot
        guard saveWorkspaces() else { reservations[id] = old; return false }
        return true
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

    private var hasUnlinkedSetup: Bool {
        !setupModes.isEmpty && reservations.keys.contains { bindings.desktop(for: $0) == nil }
    }

    /// A saved setup can also have newer, defaults-only reservations.
    /// Reconnect them without adding a position to the saved arrangement.
    private func connectSavedSetup(in observation: NativeDesktopObservation) {
        guard hasUnlinkedSetup, !setup.busy,
              let map = WorkspaceSetupMap(screens: model.workspaceDisplays(), observation: observation) else { return }
        var linked = bindings
        guard linked.connectExisting(reservations, in: map) else { return }
        bindings = linked
    }

    func continuitySettings(on display: DisplayID?, selecting selected: NativeSpaceID? = nil,
                            in expected: DesktopNavigation? = nil) -> WorkspaceContinuitySettings? {
        guard !suspended, navigation == nil, opening == nil,
              let (here, observation) = model.workspaceDesktop(on: display) else { return nil }
        let proof = DesktopNavigation(observation, display: here.displayID)
        let desktop = SavedLayoutDesktop(displayID: here.displayID, spaceID: selected ?? here.spaceID)
        guard expected == nil || expected == proof,
              desktop == here || proof?.order.contains(desktop.spaceID) == true else { return nil }
        bindings.reconcile(observation)
        connectSavedSetup(in: observation)
        let entry = bindings.entry(for: desktop)
        let following = entry.map { automatic.contains($0.id) } ?? false
        let map = model.workspaceDisplays().first(where: { $0.id == here.displayID }).flatMap {
            DesktopBarSnapshot(display: $0, observation: observation, bindings: bindings,
                               sessions: model.desktopBarSessions(on: here.displayID), thumbnails: true,
                               emptyDesktops: model.emptyDesktops)
        }
        return WorkspaceContinuitySettings(desktop: desktop, entry: entry, navigation: proof,
            position: position(for: desktop, in: proof), originalPosition: entry.flatMap { reservations[$0.id] },
            saved: keepsWorkspaces, following: following, paused: following && entry.flatMap { tracking[$0.id] } == nil,
            otherNames: bindings.catalog.entries.filter { $0.id != entry?.id }.map(\.name),
            desktops: map?.items ?? [], arrangement: entry.flatMap { memories[$0.id]?.capture })
    }

    func goToDesktop(_ draft: WorkspaceContinuitySettings) {
        guard !draft.hasChanges, let proof = draft.navigation else { return }
        visitDesktop(draft.desktop.spaceID, expected: proof)
    }

    var unpairedWorkspaces: [WorkspaceCatalog.Entry] {
        bindings.catalog.entries.filter { bindings.desktop(for: $0.id) == nil }
    }

    /// Reuse a saved workspace without opening an app or moving any window.
    func reconnect(_ entry: WorkspaceCatalog.Entry, to draft: WorkspaceContinuitySettings) -> Bool {
        let desktop = draft.desktop
        guard !suspended, navigation == nil, opening == nil, !draft.hasChanges, draft.isHere,
              draft.entry == nil, unpairedWorkspaces.contains(entry),
              let (current, observation) = model.workspaceDesktop(on: desktop.displayID), current == desktop,
              draft.navigation == DesktopNavigation(observation, display: desktop.displayID),
              bindings.rebind(entry.id, to: desktop, observation: observation) else { return false }
        // Settings names a link that lasts only until the user quits.
        keepReservation(entry.id, at: desktop, observation: observation)
        dockSchedule.invalidateTopology()
        return true
    }

    enum WorkspaceAction { case useMode, applyLayout }

    /// Only the saved choices of the verified current desktop authorize an
    /// action. Selecting a card, editing a draft or saving it never does.
    func perform(_ action: WorkspaceAction, for draft: WorkspaceContinuitySettings) -> String? {
        let desktop = draft.desktop
        let changed = "The workspace changed. Reload it and try again."
        guard !suspended, navigation == nil, opening == nil, !draft.hasChanges, draft.isHere,
              let entry = draft.entry, bindings.entry(for: desktop) == entry,
              let (current, _) = model.workspaceDesktop(on: desktop.displayID), current == desktop else { return changed }
        switch action {
        case .useMode:
            guard model.useWorkspaceDefault(on: desktop) else { return changed }
        case .applyLayout:
            guard let file = entry.defaultLayoutFile, model.applySavedLayoutAction(file, on: desktop, selectedInSettings: true)
            else { return "Check the Saved Layout and the windows on this desktop." }
        }
        return nil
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
              let (here, observation) = model.workspaceDesktop(on: desktop.displayID),
              settings.isHere ? here == desktop : settings.navigation?.current == here.spaceID,
              settings.navigation == nil || DesktopNavigation(observation, display: desktop.displayID) == settings.navigation,
              bindings.entry(for: desktop) == settings.entry, settings.alreadySaved == keepsWorkspaces,
              !keepsWorkspaces || settings.keep,
              settings.originalPosition == settings.entry.flatMap({ reservations[$0.id] }),
              settings.wasFollowing == (settings.entry.map { automatic.contains($0.id) } ?? false)
        else { return changed }
        var next = bindings
        guard name.utf8.count <= 256, name.rangeOfCharacter(from: .controlCharacters) == nil,
              settings.canKeepNumber || !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let id = next.assignWorkspace(name: name, to: desktop, observation: observation, selection: settings.navigation,
                  displayNumber: (model.workspaceDisplays().firstIndex { $0.id == desktop.displayID } ?? 0) + 1) else {
            return "Choose a unique workspace name and try again."
        }
        if defaultFile != settings.entry?.defaultLayoutFile,
           !next.setDefault(defaultFile, for: id, library: Set(model.savedLayoutActions.entries.map(\.file))) {
            return model.savedLayoutsEnabled ? "That Saved Layout is no longer available. Choose another layout." : BetterTileModel.savedLayoutsOff
        }

        next.setDefaultMode(settings.defaultMode, for: id)
        var choice = settings.keep ? settings.signIn : .off
        if settings.keep, !setupModes.isEmpty, settings.originalPosition == nil, choice == .off {
            guard let position = settings.position else {
                return "Check the display and desktop order before saving this workspace."
            }
            choice = .reconnect(position)
        }
        var slot: WorkspaceReservation?
        if case let .reconnect(value) = choice {
            if value != settings.originalPosition {
                guard let proof = DesktopNavigation(observation, display: desktop.displayID),
                      proof == settings.navigation, value == settings.position,
                      value == position(for: desktop, in: proof) else { return changed }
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
            guard here == desktop, model.canRememberWorkspaceChanges,
                  let (memory, windows) = checkpoint(on: desktop, requiring: nil) else {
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
        model.statusMessage = name.isEmpty ? "Saved defaults for \(settings.desktopTitle)." : "Saved “\(name)”."
        return nil
    }

    private func missionControl(_ title: String, detail: String) {
        let prompt = WorkspacePrompt(title, detail: detail, icon: "rectangle.3.group", action: "Open Mission Control")
        if present(prompt) == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app"))
        }
    }

    private func explain(_ message: String) {
        let prompt = WorkspacePrompt("Desktop Workspaces", detail: message, icon: "info.circle", action: "OK")
        prompt.dismissible = false
        _ = ask(prompt)
    }

    static let switcherOff = "Window Switcher is off."
    private static let lastShortcutKey = "BetterTileLastSwitcherShortcut"

    /// The user turned a working switcher off. Off alone does not say that: on
    /// a new Mac it is the start value, and an earlier build also stored it for
    /// a user who wanted no Tab shortcut and opened the list with a command.
    /// Only the step from a shortcut to Off stores the last shortcut.
    var switcherIsTurnedOff: Bool {
        switching.shortcut == .off && defaults?.string(forKey: Self.lastShortcutKey) != nil
    }

    /// The shortcut that `setSwitcherEnabled(true)` uses: the last one, or Option-Tab.
    var shortcutWhenTurnedOn: Trigger {
        defaults?.string(forKey: Self.lastShortcutKey) == Trigger.command.rawValue ? .command : .option
    }

    /// The switch of the Window Switcher. Off is the shortcut choice Off, and
    /// on brings back the last choice.
    func setSwitcherEnabled(_ enabled: Bool) {
        guard enabled != (switching.shortcut != .off) else { return }
        guard enabled else { chooseShortcut(.off); return }
        let choice = shortcutWhenTurnedOn
        chooseShortcut(choice)
        // The row has no list of shortcuts, so it names what is in the way.
        if switching.problem != nil, let conflict = shortcutConflictDetail(choice, choosing: true) { switching.problem = conflict }
    }

    func chooseShortcut(_ choice: Trigger) {
        switching.problem = nil
        if choice == trigger && choice == switching.shortcut { return }
        let previous = trigger
        if choice != .off {
            guard model.workspaceAvailable else {
                switching.problem = "Check Accessibility and turn on BetterTile shortcuts. Choose a shortcut that’s free."
                return
            }
            if let conflict = shortcutConflictDetail(choice, choosing: true) {
                switching.problem = conflict
                return
            }
        }
        // A command loses to a stored choice, but a new choice must not take its keys.
        if let holder = model.commandHolding(choice.keys) {
            switching.problem = "Conflicts with \(model.commands.title(holder)). Choose another shortcut."
            return
        }
        selectTrigger(choice, interactive: false)
        guard trigger == choice else {
            if previous != .off { selectTrigger(previous, interactive: false) }
            else if switching.shortcut == .command { retryCommand() }
            switching.problem = Self.shortcutInUse
            return
        }
        if choice == .off {
            if switching.shortcut != .off { defaults?.set(switching.shortcut.rawValue, forKey: Self.lastShortcutKey) }
            // A command can open the list without the shortcut.
            cancelPicker()
        }
        switching.shortcut = trigger
        defaults?.set(trigger.rawValue, forKey: Self.shortcutKey)
        // A command can now have the keys that the switcher held.
        if !model.commandSettings.settings.shortcuts.isEmpty { model.refreshSavedLayoutActions() }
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
            switching.problem = Self.unavailable
            return
        }
        switching.dock = enabled
        defaults?.set(enabled, forKey: Self.dockKey)
        refreshDockObservation()
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "Desktop Workspaces")
        menu.delegate = self
        menu.autoenablesItems = false
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func action(_ title: String, _ symbol: String?, checked: Bool = false, enabled: Bool = true, note: String? = nil,
                    _ body: @escaping (WorkspaceRuntime) -> Void) {
            let item = WorkspaceMenuItem(title: title, symbol: symbol) { [weak self] in
                if let self { body(self) }
            }
            item.isEnabled = enabled
            item.state = checked ? .on : .off
            item.subtitle = note
            menu.addItem(item)
        }
        func command(_ command: AppCommand, _ target: CommandTarget, showsReason: Bool = false) {
            menu.addItem(model.commands.menuItem(command, target, showsReason: showsReason))
        }
        if hasWorkspaceStore {
            let revision = setup.revision
            menu.addItem(.sectionHeader(title: "Setup"))
            if setup.busy {
                action("Cancel", "xmark.circle", enabled: true) { $0.cancelSetup() }
            } else {
                command(.action(.saveSetup), .init(setupRevision: revision))
                command(.action(.restoreSetup), .init(setupRevision: revision))
            }
        }
        menu.addItem(.sectionHeader(title: "Windows"))
        command(.action(.windowSwitcher), .menu, showsReason: true)
        command(.toggle(.desktopBar), .menu, showsReason: true)
        let settings = NSMenu(title: "Switching & Dock")
        for page in SettingsDestination.switchingDestinations {
            settings.addItem(WorkspaceMenuItem(title: page.rawValue + "…", symbol: page.symbolName) { [weak model] in
                model?.requestedSettingsDestination = page
                model?.openSettings()
            })
        }
        let switching = menu.addItem(withTitle: "Switching & Dock", action: nil, keyEquivalent: "")
        switching.showIcon(AppCommand.action(.openSettings).menuImage())
        switching.submenu = settings
        let context = model.workspaceDesktop()
        if let context { bindings.reconcile(context.1) }
        let current = context.flatMap { bindings.entry(for: $0.0) }
        menu.addItem(.sectionHeader(title: current?.customName ?? "Current desktop"))
        command(.action(.nameDesktop), .init(desktop: context?.0))
        if context == nil {
            action("Focus an app on an available desktop", nil, enabled: false) { _ in }
        }
        if let current, let (desktop, _) = context {
            if let file = current.defaultLayoutFile {
                let layout = model.savedLayoutActions.entries.first { $0.file == file }
                let off = !model.savedLayoutsEnabled
                action(layout.map { "Apply “\($0.name)”" } ?? (off ? "Apply Linked Layout" : "Linked layout unavailable"),
                       AppCommand.savedLayout(file: file).symbolName,
                       enabled: layout != nil, note: off ? BetterTileModel.savedLayoutsOff : nil) {
                    $0.apply(file, on: desktop)
                }
                menu.items.last?.showIcon(AppCommand.savedLayout(file: file).menuImage(panes: model.savedLayoutPanes(.savedLayout(file: file))))
            }
            if setupModes[current.id] == nil {
                action("Remove Workspace…", "trash", enabled: !setup.busy && navigation == nil) {
                    $0.confirmRemoval(current, desktop: desktop)
                }
            } else {
                action("Remove Workspace…", "trash", enabled: false, note: "Part of the saved setup") { _ in }
            }
        }
        let others = bindings.catalog.entries.filter { $0.id != current?.id }
        if !others.isEmpty { menu.addItem(.sectionHeader(title: "Other workspaces")) }
        for entry in others {
            if bindings.desktop(for: entry.id) != nil {
                command(.workspace(entry.id.rawValue), .menu)
            } else {
                if setupModes[entry.id] == nil && (reservations[entry.id] != nil || entry.remindAtSignIn) {
                    action("Do Nothing at Sign-In for “\(entry.name)”", "bell.slash") {
                        if !$0.setReservation(nil, for: entry.id) {
                            $0.explain($0.store?.problem ?? "BetterTile couldn’t save the change.")
                        }
                    }
                }
                action("Use This Desktop for “\(entry.name)”", "link", enabled: current == nil && context != nil) { runtime in
                    guard let (desktop, observation) = runtime.model.workspaceDesktop(), context?.0 == desktop,
                          runtime.bindings.rebind(entry.id, to: desktop, observation: observation) else {
                        runtime.report("The desktop changed. Open the menu and choose again.", title: "The desktop changed",
                                       detail: "Open the menu and choose again.", on: context?.0.displayID)
                        return
                    }
                    if !runtime.keepReservation(entry.id, at: desktop, observation: observation) {
                        let title = "Linked “\(entry.name)” to this desktop"
                        runtime.report(title + ". " + Self.linkNote, title: title, detail: Self.linkNote,
                                       kind: .success, on: desktop.displayID)
                    }
                    runtime.dockSchedule.invalidateTopology()
                }
                action("Create Desktop for “\(entry.name)”…", AppCommand.action(.addDesktop).symbolName, enabled: navigation == nil && model.workspaceAvailable) {
                    $0.addDesktop(for: entry)
                }
            }
        }
        menu.addItem(.sectionHeader(title: "Manage desktops"))
        command(.action(.addDesktop), .menu)
        if reservations.keys.contains(where: { setupModes[$0] == nil }) {
            action("Reconnect Desktops Now", "arrow.clockwise", enabled: !suspended && navigation == nil) { runtime in
                runtime.loginTask?.cancel()
                runtime.loginTask = Task { [weak runtime] in await runtime?.prepareReservedWorkspaces(chosen: true) }
            }
        }
        action("Import Workspace Setup…", "arrow.down.doc", enabled: !suspended && navigation == nil) { runtime in
            runtime.suspended = true
            defer { runtime.suspended = false }
            runtime.chooseWorkspaceSetup()
        }
        if let problem = store?.problem { action(problem, "exclamationmark.triangle", enabled: false) { _ in } }
    }

    private func confirmRemoval(_ entry: WorkspaceCatalog.Entry, desktop: SavedLayoutDesktop) {
        let prompt = WorkspacePrompt("Remove “\(entry.name)”?",
            detail: "Remove its name, positions and sign-in choice. Your desktop, windows and Saved Layouts stay in place.",
            icon: "trash", action: "Remove")
        prompt.destructive = true
        guard present(prompt) == .alertFirstButtonReturn, bindings.entry(for: desktop) == entry,
              model.workspaceDesktop(on: desktop.displayID)?.0 == desktop else { return }
        let id = entry.id
        let oldBindings = bindings
        let reservation = reservations[id]
        let memory = memories.removeValue(forKey: id)
        let followed = automatic.remove(id) != nil
        let windows = tracking.removeValue(forKey: id)
        reservations[id] = nil
        bindings.remove(id)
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

    /// Only follow the same live windows after an explicit Remember or Restore.
    /// Closing, minimizing or replacing a window must not erase a role.
    func remember(_ id: WorkspaceID, on desktop: SavedLayoutDesktop) -> Bool {
        guard bindings.desktop(for: id) == desktop, model.workspaceDesktop(on: desktop.displayID)?.0 == desktop,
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
                 requiring verified: SavedLayoutCaptureSetup? = nil, reviewedAt: UInt64? = nil) -> Bool {
        guard bindings.desktop(for: id) == desktop, model.workspaceDesktop(on: desktop.displayID)?.0 == desktop,
              let saved = memories[id],
              let applier = model.savedLayoutApplier, !applier.isBusy,
              let state = try? applier.snapshot(),
              let setup = try? applier.captureSetup(displayID: desktop.displayID, requiring: desktop, from: state),
              setup.omitted == 0 else { return false }
        let revision = reviewedAt ?? model.workspaceBindingRevision
        let ids = Set(setup.windows.map(\.id))
        guard model.workspaceBindingsAreCurrent(ids, asOf: revision) else { return false }
        if let verified {
            guard verified.windows == setup.windows, verified.session == setup.session,
                  verified.workArea == setup.workArea else { return false }
        }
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
            return restore(id, on: desktop, choices: pinned, requiring: setup, reviewedAt: revision)
        }
        guard match.choicesNeeded.isEmpty, match.pendingSlots.isEmpty, let plan = match.plan,
              let review = applier.restoreReview(saved.capture, on: desktop, choices: plan.assignments, in: state)
        else { return false }
        // A cancelled or partial transaction must never become a new checkpoint.
        tracking[id] = nil
        model.settingsSavedLayoutApplyStarted()
        applier.start(saved.capture, displayID: desktop.displayID, choices: plan.assignments, requiring: desktop,
            reviewed: review, validating: { [weak self] in
                guard let self else { return false }
                return memories[id]?.capture == saved.capture && bindings.desktop(for: id) == desktop
                    && model.workspaceBindingsAreCurrent(ids, asOf: revision)
            }, onSuccess: { [weak self] in
                guard let self, automatic.contains(id), memories[id]?.capture == saved.capture,
                      bindings.desktop(for: id) == desktop else { return }
                tracking[id] = ids
            })
        return true
    }

    func reviewMatches(_ document: SavedLayoutDocument, review: WorkspaceRestoration.MatchReview,
                       rows: [WindowSwitcherRow], workspace: String? = nil) -> [String: WindowID]? {
        let prompt = WorkspacePrompt("Match windows to positions",
            detail: (workspace.map { $0 + ". " } ?? "") + "Choose one window for each highlighted position. Nothing moves until you restore.",
            icon: "rectangle.split.2x1", action: workspace == nil ? "Restore" : "Continue")
        prompt.canSubmit = false
        var result: [String: WindowID] = [:]
        let content = WorkspaceMatchList(document: document, review: review, rows: rows) { [weak prompt] selections in
            result = selections
            prompt?.canSubmit = review.canSubmit(selections)
        }
        prompt.accessory = AnyView(content.frame(height: CGFloat(min(review.candidates.count * 62 + 12, 360))))
        guard present(prompt) == .alertFirstButtonReturn, review.canSubmit(result) else { return nil }
        return result
    }

    private static func runningApps() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    func restoreTarget(_ id: WorkspaceID) -> WorkspaceRestorePlan.Target? {
        guard let desktop = bindings.desktop(for: id), let capture = memories[id]?.capture else { return nil }
        return .init(id: id, desktop: desktop, capture: capture)
    }

    func startRestoring(_ target: WorkspaceRestorePlan.Target) {
        tracking[target.id] = nil
        model.settingsSavedLayoutApplyStarted()
    }

    func finishRestoring(_ target: WorkspaceRestorePlan.Target, windows: Set<WindowID>) {
        if automatic.contains(target.id), restoreTarget(target.id) == target { tracking[target.id] = windows }
    }

    /// A layout always needs a new review after its apps open.
    private func confirmOpening(_ apps: [ApplicationChoice], on desktop: SavedLayoutDesktop,
                                valid: @escaping (WorkspaceRuntime, ApplicationChoice) -> Bool) {
        guard opening == nil, !apps.isEmpty else { return }
        let launcher = WorkspacePaneApplicationLauncher()
        let prompt = WorkspacePrompt("Open missing apps?",
            detail: "Each app chooses which windows to open. Choose the layout again to review their positions.",
            icon: "arrow.counterclockwise", action: "Open Apps")
        prompt.accessory = AnyView(ScrollView {
            Text(apps.map(\.name).joined(separator: ", ")).fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: CGFloat(min(110, 20 + apps.count * 12))))
        guard present(prompt) == .alertFirstButtonReturn else { return }
        let began = ProcessInfo.processInfo.systemUptime
        opening = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { opening = nil } }
            var failed: [String] = []
            for app in apps {
                guard !Task.isCancelled, !secureInputEnabled(), WindowCoordinator.noWorkspaceInput(since: began),
                      model.workspaceDesktop(on: desktop.displayID)?.0 == desktop, valid(self, app) else { return }
                do { _ = try await launcher.launch(app) } catch { failed.append(app.name) }
            }
            guard !Task.isCancelled else { return }
            if !failed.isEmpty {
                explain("Couldn’t open " + failed.joined(separator: ", ") + ".")
            } else {
                report("Choose the layout again to review the available windows.", title: "Apps opened",
                       detail: "Choose the layout again to review the available windows.", kind: .success, on: desktop.displayID)
            }
        }
    }

    private func apply(_ file: String, on desktop: SavedLayoutDesktop) {
        closeDrawer()
        if !model.applySavedLayoutAction(file, on: desktop) {
            explain("The layout or destination is unavailable. Check the current desktop and Saved Layouts.")
        }
    }

    private func refreshDockObservation() {
        dockTask?.cancel()
        dockTask = nil
        dismissDock()
        if model.workspaceAvailable, switching.dock || hoverApps { startDockChecks() }
    }

    func startDockChecks() {
        dockTask?.cancel()
        dockTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = await self?.checkDock() else { return }
                do { try await Task.sleep(for: delay, tolerance: min(delay / 10, .milliseconds(4))) } catch { return }
            }
        }
    }

    /// One check and the pause before the next. Frames of a moving bar run
    /// separately, so a slow Dock read never holds one up.
    private func checkDock() async -> Duration {
        let delay = await sampleDock()
        let now = ContinuousClock.now
        var next = min(delay, dockSchedule.followDelay(at: now) ?? delay)
        if let watchUntil, now < watchUntil { next = min(next, .milliseconds(16)) }
        // Fresh positions keep the prediction between two frames short.
        if barSlide.isMoving, dockSlide != nil { next = .milliseconds(8) }
        return next
    }

    private func watchClosely(until deadline: ContinuousClock.Instant) {
        watchUntil = max(watchUntil ?? deadline, deadline)
    }

    private static func screen(at frame: NSRect) -> NSScreen? {
        NSScreen.screens.first { $0.frame == frame }
    }

    private func clearThumbnails() {
        thumbnails?.close()
        thumbnails = nil
    }

    private func closeDrawer(animated: Bool = true) {
        if holdingRetreatingDock { dockSchedule.geometryChanged(at: .now) }
        drawerSearch.reset()
        emptyDockApp = nil
        interaction = .closed
        retireDrawer(animated: animated)
    }

    /// Release everything the open panel could act on. Its pictures stay
    /// only until the last frame has left the screen.
    private func retireDrawer(animated: Bool = true) {
        drawerRows = nil
        drawerFrame = nil
        previewLayout = nil
        previewArea = nil
        previewAnchor = nil
        previewDisplay = nil
        previewIsStale = false
        tileLeftAt = nil
        let pictures = picker == nil ? thumbnails : nil
        if picker == nil { thumbnails = nil }
        panels.hideDrawer(animated: animated) { pictures?.close() }
    }

    /// Existing workspace notifications also cover Dock restarts and new tiles.
    func dockMayResize() {
        guard dockTask != nil else { return }
        emptyDockApp = nil
        dockSchedule.geometryChanged(at: .now)
        dockSchedule.invalidateTopology()
        observer.stopWaitingForMovement()
        startDockChecks()
        watchClosely(until: .now + .milliseconds(650))
    }

    /// The desktop, a gesture or another panel makes actions unsafe for a
    /// moment. Keep the bar and its last snapshot where they are. A preview
    /// under the pointer stays too and gets new cards afterwards.
    private func pauseDock() {
        guard placement != nil || interaction != .closed else { return }
        dockRevision &+= 1
        panels.endBarKeyboard()
        barChangedDesktop = true
        dockSchedule.invalidateTopology()
        if case .preview = interaction, picker == nil, !suspended, let main = readScreens().first,
           keepsPreview(at: CoordinateConverter.pointToTopLeft(readPointer(), mainScreenFrame: main)) {
            previewIsStale = true
        } else {
            closeDrawer(animated: false)
        }
        // The next check ends the pause, or removes the panels if a display
        // changed or access is gone.
        if dockTask != nil { startDockChecks() }
    }

    private func dismissDock(resetSchedule: Bool = true, keepingPreview: Bool = false) {
        if observer.stopWaitingForMovement(), resetSchedule, dockTask != nil { startDockChecks() }
        dockRevision &+= 1
        if !keepingPreview { closeDrawer(animated: false) }
        if placement != nil, barSlide.destination == 0 { barLeftAt = .now }
        barClock.stop()
        barSlide.jump(to: 0)
        foldIsClosing = false
        placement = nil
        barNavigation = nil
        switching.barNotice = nil
        bar = nil
        barAppearance = nil
        barDisplay = nil
        barChangedDesktop = false
        dockSlide = nil
        dockMissedAt = nil
        approach = DesktopBarApproach()
        holdingRetreatingDock = false
        keepsBarFrame = false
        keptDesktop = nil
        edgeDisplays = []
        edgeTopology = nil
        edgeUntil = nil
        railIsHeld = false
        if resetSchedule {
            pointerNearDock = false
            lastPointer = nil
            watchUntil = nil
            dockSchedule = DockProbeSchedule()
        }
        lastDock = nil
        lastTile = nil
        if keepingPreview { panels.hideControl() } else { panels.hideDock() }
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

    func setShowsChevron(_ enabled: Bool) {
        guard switching.showsChevron != enabled else { return }
        switching.showsChevron = enabled
        switching.barFolded = false
        defaults?.set(enabled, forKey: Self.chevronKey)
        defaults?.removeObject(forKey: Self.foldedKey)
        dismissDock()
    }

    func setBarSize(_ size: SwitchingSize) {
        guard switching.barSize != size else { return }
        switching.barSize = size
        defaults?.set(size.rawValue, forKey: Self.barSizeKey)
        if !switching.followsDockSize { dismissDock() }
    }

    func setBarPlacement(_ value: DesktopBarPlacement) {
        guard switching.barPlacement != value else { return }
        switching.barPlacement = value
        defaults?.set(value.rawValue, forKey: Self.barPlacementKey)
        refreshDockObservation()
    }

    func setBarDisplay(_ display: DesktopBarDisplay) {
        guard switching.barDisplay != display else { return }
        switching.barDisplay = display
        defaults?.set(display.rawValue, forKey: Self.barDisplayKey)
        refreshDockObservation()
    }

    func setBarStayVisible(_ enabled: Bool) {
        guard switching.stayVisible != enabled else { return }
        switching.stayVisible = enabled
        defaults?.set(enabled, forKey: Self.stayVisibleKey)
        refreshDockObservation()
    }

    func setBarOverflow(_ mode: DesktopBarOverflow) {
        guard switching.barOverflow != mode else { return }
        switching.barOverflow = mode
        defaults?.set(mode.rawValue, forKey: Self.overflowKey)
        if placement?.bar.overflows == true { dismissDock() }
    }

    func setBarFinish(_ finish: DesktopBarFinish) {
        guard switching.barFinish != finish else { return }
        switching.barFinish = finish
        defaults?.set(finish.rawValue, forKey: Self.barFinishKey)
        dismissDock()
    }

    func setSwitcherDisplay(_ value: SwitcherDisplay) {
        switching.switcherDisplay = value
        defaults?.set(value.rawValue, forKey: Self.switcherDisplayKey)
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

    /// Show the same preview again with its new look, under the menu that changed it.
    private func changePreview(_ change: (WorkspaceRuntime) -> Void) {
        guard case let .preview(.application(app), _) = interaction, let area = previewArea, let anchor = previewAnchor,
              let main = readScreens().first else { return }
        let tile = previewLayout?.tile, shown = interaction, display = previewDisplay
        change(self)
        guard interaction != shown else { return }
        interaction = shown
        showAppPreview(app, in: area, anchor: anchor, main: main, tile: tile)
        if drawerFrame != nil { previewDisplay = display }
    }

    func setDockPreviewAxis(_ axis: DockWindowPreviewLayout.Axis) {
        guard switching.previewAxis != axis else { return }
        switching.previewAxis = axis
        defaults?.set(axis.rawValue, forKey: Self.previewAxisKey)
        if case .preview(.application, _) = interaction { closeDrawer() }
    }

    func setDockHover(_ enabled: Bool) {
        switching.problem = nil
        if enabled && !model.workspaceAvailable {
            switching.problem = Self.unavailable
            return
        }
        switching.hoverApps = enabled
        defaults?.set(enabled, forKey: Self.independentHoverKey)
        refreshDockObservation()
    }

    /// The shortcut choice is not a default. Resetting it could turn off
    /// Window Switcher, so the page says that it stays.
    func resetSwitcherSettings() {
        setSwitcherDisplay(.pointer)
        setIncludeOtherDesktops(true)
        setSwitcherStyle(.grid)
        setSwitcherSize(.medium)
    }

    func resetPreviewSettings() {
        setDockHover(false)
        setDockPreviewAxis(.horizontal)
        setPreviewStyle(.regular)
        setPreviewSize(.medium)
    }

    func resetDesktopBarSettings() {
        setDesktopBarEnabled(false)
        setBarPlacement(.dock)
        setBarDisplay(.main)
        setBarStayVisible(false)
        setDesktopBarStyle(.numbers)
        setBarOverflow(.pages)
        setBarFinish(.clear)
        setMatchDockSize(true)
        setBarSize(.medium)
        setShowsChevron(false)
    }

    /// A press carries the same desktop ID and order that were drawn.
    func visitDesktop(_ id: NativeSpaceID, from snapshot: DesktopBarSnapshot) {
        visitDesktop(id, expected: snapshot.navigation)
    }

    /// A click on the bar. A visit that still settles stops the bar from
    /// acting for a moment. Keep only the last click of that moment.
    func chooseDesktop(_ id: NativeSpaceID, from snapshot: DesktopBarSnapshot) {
        guard !switching.barFolded, barTakesClicks, bar?.navigation == snapshot.navigation else { return }
        if dockReadiness == .ready, !barChangedDesktop, interruptedVisit == nil {
            visitDesktop(id, from: snapshot)
        } else if dockReadiness == .ready || travelling?.displayID == snapshot.navigation.display || model.isStabilizingSpace {
            let live = (model.settlingDesktopTopology() ?? model.workspaceTopology())?.currentSpace(on: snapshot.navigation.display)
            let visited = travelling != nil || interruptedVisit != nil ? visitPlaces : []
            keptDesktop = KeptDesktop(id: id, display: snapshot.navigation.display, order: snapshot.navigation.missionControlOrder,
                                      clicked: ProcessInfo.processInfo.systemUptime, expires: model.clock.now + Self.longestKeep,
                                      places: visited.union([snapshot.navigation.current, live].compactMap { $0 }))
            // Light its number now, and read the desktops before the visit.
            barChangedDesktop = true
            if let main = readScreens().first { followDesktopChange(main: main) }
            // The next check could be up to a second away.
            if dockTask != nil { startDockChecks() }
        }
    }

    /// The bar lit the number of the click. Draw it again as it is.
    private func forgetKeptDesktop() {
        guard keptDesktop != nil else { return }
        keptDesktop = nil
        barChangedDesktop = bar != nil
    }

    /// Drop the click when the pointer left the bar, new input arrived, the
    /// desktops are others or something else changed the desktop, such as a
    /// swipe on the trackpad. Until the bar can act, only wait.
    private func visitKeptDesktop(at point: BTPoint) {
        guard let kept = keptDesktop else { return }
        guard visibleBarRegion?.contains(point) == true, !switching.barFolded, picker == nil,
              model.clock.now < kept.expires, visitInputIsQuiet(kept.clicked),
              let bar, bar.navigation.display == kept.display, bar.navigation.missionControlOrder == kept.order,
              kept.places.contains(bar.navigation.current)
        else { forgetKeptDesktop(); return }
        guard barHasActions, !barChangedDesktop, navigation == nil, interruptedVisit == nil else { return }
        forgetKeptDesktop()
        visitDesktop(kept.id, from: bar)
    }

    private func visitDesktop(_ id: NativeSpaceID, expected: DesktopNavigation) {
        closeDrawer()
        ignoreRestingPointer()
        guard expected.current != id, !suspended else { return }
        guard !secureInputEnabled() else {
            report("Couldn’t switch desktops while a password field is active.", title: "Couldn’t switch desktops",
                   detail: "Finish with the password field, then try again.", on: expected.display)
            return
        }
        guard model.workspaceAvailable else {
            report(Self.unavailable, title: "Couldn’t switch desktops", detail: Self.unavailable, on: expected.display)
            return
        }
        guard let (origin, live) = model.navigationOrigin(on: expected.display) else {
            reportUnavailable(on: expected.display)
            return
        }
        guard let target = expected.destination(id, in: live) else {
            // The bar or map was drawn before the desktops changed. Draw it
            // again, and never guess which desktop the number meant.
            dockSchedule.invalidateTopology()
            guard live.current != id else { return }
            report("The desktops changed. Choose a desktop again.", title: "The desktops changed",
                   detail: "Choose a desktop again.", on: expected.display)
            return
        }
        navigate(from: origin, to: target)
    }

    private enum DockReadiness { case ready, paused, ended }

    /// Paused: keep what is on screen and refuse actions. Ended: permission
    /// is gone or the displays are changing, so no frame can be trusted.
    private var dockReadiness: DockReadiness {
        guard model.hasAccessibilityPermission, !model.isHoldingDisplayChange,
              switching.dock || hoverApps else { return .ended }
        return model.workspaceAvailable && !suspended && !secureInputEnabled() && picker == nil ? .ready : .paused
    }

    /// What one check learned before it reads the Dock.
    private struct DockCheck {
        let now: ContinuousClock.Instant
        let point: BTPoint
        let main: NSRect
        let changed: Bool
        let paused: Bool
        var refresh = false
        let revision: Int
    }

    @discardableResult
    func sampleDock(at now: ContinuousClock.Instant = .now) async -> Duration {
        let delay = await readAndPlace(at: now)
        guard keptDesktop != nil, let main = readScreens().first else { return delay }
        visitKeptDesktop(at: CoordinateConverter.pointToTopLeft(readPointer(), mainScreenFrame: main))
        return min(delay, .milliseconds(30))
    }

    /// Moving between desktop cells needs no window lookup. Resolve the Dock
    /// only near its edge, at a dwell deadline or for a periodic health check.
    private func readAndPlace(at now: ContinuousClock.Instant) async -> Duration {
        let screens = readScreens()
        let readiness = dockReadiness
        guard readiness != .ended, let main = screens.first else {
            if lastDock != nil || placement != nil || interaction != .closed { dismissDock() }
            return .milliseconds(250)
        }
        if barClock.isStalled(at: mediaTime()) {
            barClock.stop()
            barSlide.finish()
            finishBarMotion(main: main)
        }
        let cursor = readPointer()
        let point = CoordinateConverter.pointToTopLeft(cursor, mainScreenFrame: main)
        let changed = lastPointer != cursor
        pointerRest.track(point, at: now)
        if changed { panels.updateControlPointer(at: cursor) }
        if changed || interaction != .closed { observer.stopWaitingForMovement() }
        let edge = switching.dock ? switching.barPlacement.edge : nil
        if readiness == .paused {
            lastPointer = cursor
            checksAfterPause = true
            closeWhilePaused(at: point, now: now)
            guard placement != nil || interaction != .closed else { return .milliseconds(250) }
            let check = DockCheck(now: now, point: point, main: main, changed: changed, paused: true, revision: dockRevision)
            guard edge == nil, placement != nil else {
                return finishPaused(check, sample: nil, time: mediaTime())
            }
            let reading = await readDock(.init(
                pointer: nil, screens: screens.map { CoordinateConverter.toTopLeft($0, mainScreenFrame: main) },
                tracking: lastDock, resolveApplication: false, followMotion: true))
            guard !Task.isCancelled, check.revision == dockRevision else { return .milliseconds(16) }
            return finishPaused(check, sample: reading.sample, time: reading.time)
        }
        let expired = (interaction.deadline.map { now >= $0 } ?? false) || (edgeUntil.map { now >= $0 } ?? false)
            || (preparationDue.map { now >= $0 } ?? false)
        let watching = watchUntil.map { now < $0 } ?? false
        if watching, dockHides, edge == nil { dockSchedule.geometryChanged(at: now) }
        let resumes = previewIsStale || barChangedDesktop || checksAfterPause || keptDesktop != nil
        guard changed || expired || holdingRetreatingDock || resumes || dockSchedule.isDue(at: now)
        else { return nextDockCheck(at: now) }
        checksAfterPause = false
        lastPointer = cursor
        // With auto-hide or several displays, the Dock can reveal itself on a
        // different screen. Check the outer edge even when its last frame is known.
        let near = lastDock?.insetBy(dx: -8, dy: -8).contains(point) == true
            || lastTile?.insetBy(dx: -8, dy: -8).contains(point) == true || screens.contains { frame in
            let margin: CGFloat = lastDock == nil ? 110 : 5
            return frame.contains(cursor) && (cursor.y <= frame.minY + margin || cursor.x <= frame.minX + margin
                || cursor.x >= frame.maxX - margin)
        }
        // Wake briefly near an edge. Only a current Dock observation can
        // reveal the adjacent bar. A side bar uses its own screen geometry.
        if changed {
            if near {
                watchClosely(until: now + .milliseconds(650))
            } else if pointerNearDock {
                // An auto-hiding Dock leaves a moment after the pointer does.
                // Catch the first frame of that slide.
                watchClosely(until: now + (dockHides ? .milliseconds(1500) : .milliseconds(650)))
            } else if interaction == .closed {
                // Catch a fast approach between two slow idle checks. Away
                // from the Dock these checks read the pointer only.
                watchClosely(until: now + DockProbeSchedule.pointerFollowTime)
            }
            pointerNearDock = near
        }
        var read = dockSchedule.read(at: now, moved: changed, nearDock: near,
            overControl: visibleBarRegion?.contains(point) == true,
            trackingHover: interaction != .closed && interaction != .drawer, deadlineReached: expired)
        if read == .none, holdingRetreatingDock || resumes { read = .dock }
        guard read != .none || edge != nil && changed else { return nextDockCheck(at: now) }
        let check = DockCheck(now: now, point: point, main: main, changed: changed, paused: false,
                              refresh: read == .topology, revision: dockRevision)
        let clicked = interaction == .drawer
        // An edge bar uses screen geometry. Ask the Dock only for enabled
        // app hover or possible collisions during a reveal at the edge.
        let needsDock = edge == nil || read != .none && (hoverApps || near || dockSchedule.followDelay(at: now) != nil)
        let reading: DockCompanionObserver.Reading
        if needsDock {
            reading = await readDock(.init(
                pointer: clicked ? nil : point,
                screens: screens.map { CoordinateConverter.toTopLeft($0, mainScreenFrame: main) },
                tracking: lastDock, resolveApplication: hoverApps && !clicked, followMotion: switching.dock))
            // The state can change while the read runs. Never apply an old
            // answer to it.
            guard !Task.isCancelled, check.revision == dockRevision, dockReadiness == .ready else {
                if check.refresh { dockSchedule.invalidateTopology() }
                return .milliseconds(16)
            }
            dockSchedule.recordGeometry(reading.sample?.dock, tile: reading.sample?.hoveredFrame, at: now)
        } else {
            reading = .init(sample: lastDock.map { .init(dock: $0, hoveredBundleID: nil) }, time: mediaTime())
        }
        if let edge {
            return sampleEdge(edge, point: point, main: main, sample: reading.sample, now: now,
                              refresh: check.refresh, changed: changed)
        }
        return sampleBeside(check, sample: reading.sample, time: reading.time)
    }

    /// The Dock has no usable position: its list is off screen, or it did not
    /// answer. One missed answer never moves the bar.
    private func dockIsAway(at now: ContinuousClock.Instant) -> Bool {
        let since = dockMissedAt ?? now
        dockMissedAt = since
        // A missed answer in a slide changes nothing yet: the bar goes on at
        // the last speed. A Dock that was leaving is soon out of reach.
        if dockSlide != nil, barSlide.hidden < 1 {
            return now >= since + (barSlide.destination == 1 ? .milliseconds(30) : .milliseconds(250))
        }
        return dockSlide != nil || barSlide.destination == 1 || now >= since + .milliseconds(250)
    }

    /// The pointer, the keyboard or an open drawer still uses a bar that was
    /// fully shown. It stays while the Dock leaves without it.
    private func barIsInUse(at point: BTPoint, now: ContinuousClock.Instant, slide: DockSlide?) -> Bool {
        guard let shown = lastDock, let display = barDisplay, let region = visibleBarRegion, dockSlide == nil,
              barSlide.hidden == 0, barSlide.destination == 0,
              slide.map({ $0.shown == shown && $0.screen == display.frame }) ?? true else { return false }
        let approaching = approach.track(point, from: shown, to: region, on: display.frame, retreating: true, at: now)
        if approaching || interaction == .drawer || panels.barHasKeyboard { return true }
        // A desktop preview comes from the bar, and the pointer returns there.
        if case .preview(.desktop, _) = interaction { return keepsPreview(at: point) }
        return false
    }

    /// The Dock left and the pointer kept the bar. Read the desktops as for a
    /// resting Dock, or the bar would refuse every click after the first
    /// visit. The place where the Dock rests keeps the bar where it is.
    private func refreshHeldBar(_ check: DockCheck) -> Bool {
        guard holdingRetreatingDock, let dock = lastDock, check.refresh || barChangedDesktop
                || barAppearance != model.configuration.overlayAppearance else { return true }
        if placeDesktopBar(dock: dock, main: check.main, refresh: true, tile: lastTile) { return true }
        dismissDock(resetSchedule: false, keepingPreview: keepsHeldPreview(at: check.point))
        return false
    }

    private func sampleBeside(_ check: DockCheck, sample: DockCompanionObserver.Sample?, time: Double) -> Duration {
        let now = check.now, point = check.point, main = check.main
        guard let sample else {
            trackTile(shown: false, now: now)
            let away = dockIsAway(at: now)
            holdingRetreatingDock = barIsInUse(at: point, now: now, slide: nil)
            if away {
                if lastDock != nil { dockHides = true }
                if !holdingRetreatingDock { sendBar(to: 1, main: main) }
            }
            guard refreshHeldBar(check) else { return .milliseconds(180) }
            if check.refresh { checkPreviewDisplay() }
            refreshPreview(at: point, main: main)
            advancePreview(at: point, now: now)
            // Nothing is on screen and the Dock is gone. Start over with the
            // next Dock instead of keeping a panel for an old one. A preview
            // that just closed finishes its exit first.
            if interaction == .closed, !panels.isRetiring, !barSlide.isMoving, placement == nil || barSlide.hidden == 1,
               lastDock != nil, let dockMissedAt, now >= dockMissedAt + .seconds(1) {
                dismissDock(resetSchedule: false)
            }
            return min(.milliseconds(120), holdingRetreatingDock ? .milliseconds(60) : nextDockCheck(at: now))
        }
        dockMissedAt = nil
        if let slide = sample.slide, slide != dockSlide, sample.dock != lastSlidingDock {
            lastMotionChange = now
            lastSlidingDock = sample.dock
            watchClosely(until: now + .milliseconds(180))
        }
        // A small permanent change in the Dock's inset is a new resting
        // position. Never enable interaction on a partially hidden list.
        if let slide = sample.slide, !slide.fullyInside || now < lastMotionChange + .milliseconds(80) {
            dockHides = true
            trackTile(shown: false, now: now)
            holdingRetreatingDock = barIsInUse(at: point, now: now, slide: slide)
            if switching.dock, !holdingRetreatingDock {
                if check.refresh || lastDock != slide.shown || barDisplay?.frame != slide.screen || placement == nil
                    || barChangedDesktop {
                    guard placeDesktopBar(dock: slide.shown, main: main, refresh: true, parked: true) else {
                        if lastDock != nil { dismissDock(resetSchedule: false, keepingPreview: keepsHeldPreview(at: point)) }
                        return .milliseconds(180)
                    }
                }
                dockSlide = slide
                if placement?.besideDock == true {
                    barSlide.follow(slide.progress, sampled: time, now: mediaTime(), fades: reduceMotion())
                    startBarMotion(main: main)
                } else { sendBar(to: 1, main: main) }
            } else {
                guard refreshHeldBar(check) else { return .milliseconds(180) }
                if check.refresh { checkPreviewDisplay() }
            }
            refreshPreview(at: point, main: main)
            advancePreview(at: point, now: now)
            return nextDockCheck(at: now)
        }
        holdingRetreatingDock = false
        dockSlide = nil
        trackTile(shown: true, now: now)
        let dock = sample.dock
        // Keep the panel, its pointer corridor and the bar on the same
        // geometry while magnification changes the tile beneath them.
        let tile: BTRect?
        if case let .preview(.application(app), _) = interaction, sample.hoveredBundleID == app {
            tile = sample.hoveredFrame ?? lastTile
        } else {
            tile = drawerFrame == nil ? sample.hoveredFrame : lastTile
        }
        if check.refresh || lastDock != dock || lastTile != tile || barChangedDesktop || keepsBarFrame && releasesBarFrame(at: point)
            || barAppearance != model.configuration.overlayAppearance {
            guard placeDesktopBar(dock: dock, main: main, refresh: check.refresh || barChangedDesktop, tile: tile,
                                  showingBar: switching.dock) else {
                if lastDock != nil || interaction != .closed {
                    dismissDock(resetSchedule: false, keepingPreview: keepsHeldPreview(at: point))
                }
                return .milliseconds(180)
            }
        }
        if placement?.besideDock == true, barSlide.isMoving, barSlide.destination != 0 || dockSlide != nil {
            barSlide.follow(0, sampled: time, now: mediaTime(), fades: reduceMotion())
            startBarMotion(main: main)
        } else { sendBar(to: 0, main: main) }
        if let region = visibleBarRegion, let display = barDisplay {
            _ = approach.track(point, from: dock, to: region, on: display.frame, retreating: false, at: now)
        }
        refreshPreview(at: point, main: main)
        return updateHover(sample: sample, display: barDisplay, point: point, main: main, now: now, changed: check.changed)
    }

    // MARK: Paused

    /// Only a passive preview that the pointer, the keyboard or its own menu
    /// holds outlasts a pause. Clicks in it are refused until the refresh.
    private func closeWhilePaused(at point: BTPoint, now: ContinuousClock.Instant) {
        if barHasActions { panels.endBarKeyboard() }
        guard interaction != .closed else { return }
        guard case .preview = interaction, picker == nil, !suspended || previewMenuIsOpen else {
            closeDrawer(animated: picker == nil)
            return
        }
        previewIsStale = previewIsStale || !model.workspaceAvailable
        advancePreview(at: point, now: now)
    }

    /// The bar still follows its Dock or its screen edge out of sight. It
    /// keeps the last geometry, because the desktop cannot be read now.
    private func finishPaused(_ check: DockCheck, sample: DockCompanionObserver.Sample?, time: Double) -> Duration {
        guard let placement, let display = barDisplay else { return .milliseconds(55) }
        followDesktopChange(main: check.main)
        if placement.anchor == .screenEdge {
            if railIsVisible(placement, on: display, point: check.point, at: check.now) {
                sendBar(to: 0, main: check.main)
            } else { sendBar(to: 1, main: check.main) }
            return edgeUntil != nil ? .milliseconds(40) : .milliseconds(100)
        }
        if let slide = sample?.slide {
            guard slide.shown == lastDock, slide.screen == display.frame else { return .milliseconds(100) }
            dockMissedAt = nil
            guard !barIsInUse(at: check.point, now: check.now, slide: slide) else { return .milliseconds(40) }
            dockHides = true
            dockSlide = slide
            if placement.besideDock {
                barSlide.follow(slide.progress, sampled: time, now: mediaTime(), fades: reduceMotion())
                startBarMotion(main: check.main)
            } else { sendBar(to: 1, main: check.main) }
            return .milliseconds(16)
        }
        if let sample {
            dockMissedAt = nil
            guard sample.dock == lastDock else { return .milliseconds(100) }
            dockSlide = nil
            sendBar(to: 0, main: check.main)
        } else if dockIsAway(at: check.now), !barIsInUse(at: check.point, now: check.now, slide: nil) {
            sendBar(to: 1, main: check.main)
        }
        // A hiding Dock starts moving between two of these reads. The slide
        // model catches up without a jump.
        return .milliseconds(55)
    }

    /// Light up the desktop that is arriving: the chosen one at once, or the
    /// one macOS reports while its change settles. Only the drawing changes.
    /// Actions wait for the full read after the pause, which also corrects a
    /// visit that failed.
    private func followDesktopChange(main: NSRect) {
        guard barChangedDesktop, let placement, let bar, let display = barDisplay?.id else { return }
        let arriving: NativeSpaceID?
        if let keptDesktop {
            arriving = keptDesktop.display == display ? keptDesktop.id : nil
        } else if let travelling {
            arriving = travelling.displayID == display ? travelling.spaceID : nil
        } else {
            arriving = model.settlingDesktopTopology().flatMap { DesktopNavigation($0, display: display) }
                .flatMap { $0.order == bar.navigation.order ? $0.current : nil }
        }
        guard let arriving, let next = bar.arriving(at: arriving) else { return }
        installBar(placement, snapshot: next, main: main)
        barChangedDesktop = true
    }

    /// Keep one independent rail. Its display and the live Dock's display
    /// can differ. Only app hover uses the Dock owner below.
    @discardableResult
    func sampleEdge(_ edge: DockCompanionPlacement.Edge, point: BTPoint, main: NSRect,
                    sample: DockCompanionObserver.Sample?, now: ContinuousClock.Instant,
                    refresh: Bool, changed: Bool) -> Duration {
        let refresh = refresh || barChangedDesktop
        if refresh || edgeDisplays.isEmpty {
            edgeDisplays = model.workspaceDisplays()
            edgeTopology = model.desktopBarTopology(displays: edgeDisplays)
        }
        let dock: BTRect?
        if let slide = sample?.slide {
            dock = slide.progress < 1 ? slide.shown : nil
        } else {
            dock = sample?.dock
        }
        let visible = sample?.slide == nil ? sample : nil
        trackTile(shown: visible != nil, now: now)
        let owners = dock.map { frame in
            edgeDisplays.filter { DockPreviewArea(dock: frame, display: $0) != nil }
        } ?? []
        let owner = owners.count == 1 ? owners.first : nil
        let canPreview = hoverApps && owner.map { edgeTopology?.isFullscreenSpace(on: $0.id) != true } == true
        let display = switching.barDisplay.resolve(in: edgeDisplays, pointer: point)
        let destination = display.flatMap { edgeTopology?.isFullscreenSpace(on: $0.id) == true ? nil : $0 }
        let previous = barDisplay
        let tile = visible?.hoveredFrame
        var position: DockCompanionPlacement?
        let snapshot: DesktopBarSnapshot?
        var leaves = false
        if let destination {
            if refresh || previous != destination || bar == nil {
                snapshot = edgeTopology.flatMap {
                    DesktopBarSnapshot(display: destination, observation: $0, bindings: bindings,
                        sessions: model.desktopBarSessions(on: destination.id), thumbnails: barStyle == .thumbnails,
                               emptyDesktops: model.emptyDesktops)
                }
            } else { snapshot = bar }
            let rail = DockCompanionPlacement(side: edge, display: destination, dock: dock, tile: tile,
                desktopCount: snapshot?.items.count ?? 0, style: barStyle,
                thickness: switching.barSize.barThickness, showsChevron: switching.showsChevron,
                overflow: switching.barOverflow)
            if let rail {
                if railIsVisible(rail, on: destination, point: point, at: now) { position = rail }
                else if placement != nil, previous?.id == destination.id, previous?.frame == destination.frame {
                    // It leaves from where it is, without a last change of layout.
                    position = placement
                    leaves = true
                }
            } else {
                edgeUntil = nil
                switching.barNotice = "There isn’t enough room on this screen edge."
            }
            if rail != nil, snapshot == nil, barStyle != .compact {
                switching.barNotice = Self.orderNotice()
            } else if rail != nil { switching.barNotice = nil }
        } else {
            snapshot = nil
            switching.barNotice = nil
            edgeUntil = nil
        }
        let region = leaves ? nil : visibleBarRegion(for: position, snapshot: snapshot)
        switch interaction {
        case .preview(.application, _), .dwelling(.application, _):
            if !hoverApps { closeDrawer() }
            else if let dock, let owner, canPreview {
                if case let .preview(.application(app), _) = interaction, visible?.hoveredBundleID == app, let tile {
                    followAppPreview(tile, dock: dock, display: owner, region: region, main: main)
                }
                if drawerFrame?.intersection(owner.frame) != drawerFrame { closeDrawer() }
                else { closeOverlappedDrawer(dock: dock, region: region) }
            }
        case .preview(.desktop, _):
            if snapshot?.navigation != bar?.navigation { previewIsStale = true }
            closeOverlappedDrawer(dock: dock, region: region)
        case .drawer, .dwelling(.desktop, _):
            if position?.control != placement?.control || position?.bar != placement?.bar
                || snapshot?.navigation != bar?.navigation { closeDrawer() }
        case .closed:
            if position != placement || snapshot?.navigation != bar?.navigation { closeDrawer() }
        }
        if refresh { checkPreviewDisplay() }
        lastDock = dock
        lastTile = tile
        let arrives = position != nil && (placement == nil || placement?.displayID != position?.displayID)
        if arrives {
            if placement != nil { panels.retireControl() }
            barClock.stop()
            barSlide.jump(to: returnsInPlace(at: now) ? 0 : 1)
        }
        barDisplay = destination
        installBar(position, snapshot: snapshot, main: main)
        if position != nil { sendBar(to: leaves ? 1 : 0, main: main) }
        refreshPreview(at: point, main: main)
        return updateHover(sample: canPreview ? visible : nil, display: owner, point: point,
                           main: main, now: now, changed: changed)
    }

    // MARK: Bar motion

    /// A settings change or a pause can rebuild the bar. That is not an
    /// arrival, so nothing slides.
    private func returnsInPlace(at now: ContinuousClock.Instant) -> Bool {
        defer { barLeftAt = nil }
        return barLeftAt.map { now < $0 + .seconds(1) } ?? false
    }

    private func sendBar(to end: Double, main: NSRect) {
        guard placement != nil else { return }
        guard barSlide.hidden != end || barSlide.destination != end || barSlide.isMoving else {
            // The bar can arrive before the Dock's last sample. It took no
            // clicks then, and nothing moves now that would turn them on.
            if end == 0, !panels.controlTakesClicks { moveBar(main: main) }
            return
        }
        barSlide.settle(to: end, now: mediaTime(), fades: reduceMotion())
        startBarMotion(main: main)
    }

    /// Frames run only while the bar moves. Without a display to draw on,
    /// go straight to the end.
    private func startBarMotion(main: NSRect) {
        guard barSlide.isMoving else {
            if !barClock.running { finishBarMotion(main: main) }
            return
        }
        guard !barClock.running, let display = barDisplay else { return }
        let screen = Self.screen(at: CoordinateConverter.toAppKit(display.frame, mainScreenFrame: main))
        guard barClock.start(on: screen, now: mediaTime(), frame: { [weak self] time in
            self?.drawBar(at: time, main: main)
        }) else {
            barSlide.finish()
            finishBarMotion(main: main)
            return
        }
    }

    private func drawBar(at time: Double, main: NSRect) {
        guard placement != nil else { barClock.stop(); return }
        barSlide.advance(to: time)
        guard barSlide.isMoving else {
            barClock.stop()
            finishBarMotion(main: main)
            return
        }
        moveBar(main: main)
    }

    private func finishBarMotion(main: NSRect) {
        // Nothing listens for the Dock beside a rail that has left.
        if barSlide.hidden == 1, placement?.anchor == .screenEdge {
            installBar(nil, snapshot: nil, main: main)
            barSlide.jump(to: 0)
            return
        }
        moveBar(main: main)
    }

    /// The bar in top-left points as it is drawn now. Nil when it is parked
    /// behind the edge.
    private func drawnBar(_ position: DockCompanionPlacement, snapshot: DesktopBarSnapshot?) -> DockSlide.Viewport? {
        guard let region = shownRegion(for: position, snapshot: snapshot) else { return nil }
        let hidden = barSlide.hidden
        if hidden == 0 || barSlide.fades && hidden < 1 { return .init(content: position.control, visible: region) }
        guard let display = barDisplay else { return nil }
        return DockSlide.viewport(for: position, hidden: hidden, on: display.frame, region: region,
                                  scale: display.scaleFactor)
    }

    /// Clicks reach the bar only where it rests. The last fraction of a
    /// point of the spring's tail makes no visible or practical difference.
    private var barIsAtRest: Bool {
        guard let placement, let display = barDisplay, barSlide.destination == 0 else { return false }
        if barSlide.hidden == 0 { return true }
        let travel = switch placement.edge {
        case .bottom: display.frame.maxY - placement.control.minY
        case .left: placement.control.maxX - display.frame.minX
        case .right: display.frame.maxX - placement.control.minX
        }
        return !barSlide.fades && travel * barSlide.hidden < 1
    }

    /// The bar can show an older snapshot during a pause. Refuse a click
    /// instead of acting on it.
    var barHasActions: Bool { barTakesClicks && dockReadiness == .ready }
    private var barTakesClicks: Bool { barIsAtRest && dockSlide == nil }
    /// The bar arrives. It keeps a click and acts on it at rest.
    private var barHoldsClicks: Bool { !barTakesClicks && barSlide.destination == 0 }

    /// A bar beside the Dock is solid like the Dock. A bar on its own edge
    /// fades over the outer half of its way.
    private func barOpacity(for position: DockCompanionPlacement) -> Double {
        if barSlide.fades { return 1 - barSlide.hidden }
        return position.besideDock ? 1 : min(1, (1 - barSlide.hidden) * 2)
    }

    // MARK: Preview lifetime

    /// The tile leaves with its Dock. The way back to it holds the preview
    /// only as long as a pointer needs to cross it.
    private func trackTile(shown: Bool, now: ContinuousClock.Instant) {
        guard previewLayout?.tile != nil, !shown else { tileLeftAt = nil; return }
        let since = tileLeftAt ?? now
        tileLeftAt = since
        if now >= since + .milliseconds(500) { previewLayout = previewLayout?.withoutTile() }
    }

    /// An open preview belongs to the pointer, not to the Dock.
    private func advancePreview(at point: BTPoint, now: ContinuousClock.Instant) {
        switch interaction {
        case .closed, .drawer: return
        case .dwelling: interaction.hover(nil, at: now)
        case let .preview(item, _):
            interaction.hover(keepsPreview(at: point) ? item : nil, at: now)
            if case .preview = interaction { return }
            closeDrawer()
        }
    }

    private func keepsHeldPreview(at point: BTPoint) -> Bool {
        guard case .preview = interaction, drawerFrame != nil, keepsPreview(at: point) else { return false }
        return previewDisplayIsUsable
    }

    private var previewDisplayIsUsable: Bool {
        guard let previewDisplay else { return true }
        let displays = model.workspaceDisplays()
        return displays.contains { $0.id == previewDisplay.id && $0.frame == previewDisplay.frame }
            && model.desktopBarTopology(displays: displays)?.isFullscreenSpace(on: previewDisplay.id) != true
    }

    private func checkPreviewDisplay() {
        guard case .preview = interaction, previewDisplay != nil, !previewDisplayIsUsable else { return }
        closeDrawer(animated: false)
    }

    /// The windows or the desktops changed under an open preview. Read them
    /// again into the same panel. Every card carries the new revision, so an
    /// old card can never act.
    private func refreshPreview(at point: BTPoint, main: NSRect) {
        guard case let .preview(item, _) = interaction, let frame = drawerFrame, let rows = drawerRows,
              previewIsStale || !model.isWorkspaceCurrent(rows.source.generation) else { return }
        previewIsStale = false
        guard keepsPreview(at: point), previewDisplayIsUsable else { closeDrawer(); return }
        clearThumbnails()
        switch item {
        case let .application(app):
            guard hoverApps, let area = previewArea, let anchor = previewAnchor else { closeDrawer(); return }
            showAppPreview(app, in: area, anchor: anchor, main: main, tile: previewLayout?.tile, holding: point)
        case let .desktop(id):
            guard bar?.items.contains(where: { $0.id == id }) == true else { closeDrawer(); return }
            showDesktopPreview(id, frame: frame, main: main)
        }
    }

    /// Two panels never share a point, whichever of them moved.
    private func closeOverlappedDrawer(dock: BTRect?, region: BTRect?) {
        guard let drawerFrame else { return }
        if dock.flatMap({ drawerFrame.intersection($0) }) != nil
            || region.flatMap({ drawerFrame.intersection($0) }) != nil { closeDrawer() }
    }

    private func railIsVisible(_ rail: DockCompanionPlacement, on display: DisplaySnapshot, point: BTPoint,
                               at now: ContinuousClock.Instant) -> Bool {
        let current = placement?.edge == rail.edge && placement?.displayID == display.id
        let edgeX = rail.edge == .left ? display.frame.minX : display.frame.maxX
        let trigger = display.frame.contains(point) && abs(edgeX - point.x) <= 10
            && (rail.control.minY - 12...rail.control.maxY + 12).contains(point.y)
        railIsHeld = current && holdsRail && !switching.stayVisible
        if switching.stayVisible || trigger || current && (holdsRail
            || visibleBarRegion?.insetBy(dx: -6, dy: -6).contains(point) == true) {
            edgeUntil = nil
            return true
        }
        if current, barSlide.destination == 1 {
            // A leaving bar turns around when the pointer catches it.
            edgeUntil = nil
            return placement.flatMap { drawnBar($0, snapshot: bar) }?.visible.contains(point) == true
        }
        guard current else { edgeUntil = nil; return false }
        if let edgeUntil {
            if now < edgeUntil { return true }
            self.edgeUntil = nil
            return false
        }
        edgeUntil = now + .milliseconds(220)
        return true
    }

    /// A click chose what is under the pointer now. Until the pointer moves,
    /// that place asks for no preview.
    private func ignoreRestingPointer() {
        restingPointer = readScreens().first.map { CoordinateConverter.pointToTopLeft(readPointer(), mainScreenFrame: $0) }
    }

    private var holdsRail: Bool {
        switch interaction {
        case .drawer, .preview(.desktop, _): true
        default: panels.barHasKeyboard
        }
    }

    private func followAppPreview(_ tile: BTRect, dock: BTRect, display: DisplaySnapshot,
                                  region: BTRect?, main: NSRect) {
        guard let previewLayout, previewLayout.tile != tile, !panels.drawerHasKeyboard else { return }
        if let area = DockPreviewArea(dock: dock, display: display, control: region, tile: tile),
           let moved = previewLayout.following(tile, in: area),
           panels.movePreview(to: CoordinateConverter.toAppKit(moved.frame, mainScreenFrame: main)) {
            self.previewLayout = moved
            drawerFrame = moved.frame
        } else {
            closeDrawer()
        }
    }

    private func updateHover(sample: DockCompanionObserver.Sample?, display: DisplaySnapshot?, point: BTPoint,
                             main: NSRect, now: ContinuousClock.Instant, changed: Bool) -> Duration {
        guard interaction != .drawer else { return .milliseconds(160) }
        let target: HoverTarget?
        if case let .preview(active, _) = interaction, keepsPreview(at: point) { target = active }
        else if pointerButtonDown() { target = nil }
        else if !switching.barFolded, let index = placement?.desktopIndex(at: point, in: barNavigation?.viewport), let bar, bar.items.indices.contains(index) {
            target = .desktop(bar.items[index].id)
        } else { target = sample?.hoveredBundleID.map(HoverTarget.application) }
        if let restingPointer {
            if case .desktop = target, abs(point.x - restingPointer.x) <= 3, abs(point.y - restingPointer.y) <= 3 {
                return nextDockCheck(at: now)
            }
            self.restingPointer = nil
        }
        // An empty app stays quiet until the pointer leaves its icon or its
        // windows change. Do not keep scheduling sweeps for the same hover.
        if let emptyDockApp, target == .application(emptyDockApp) { return nextDockCheck(at: now) }
        emptyDockApp = nil
        // Give the pointer time to cross a row on its way to a card.
        if case let .preview(active, until) = interaction,
           case .desktop = target, target != active,
           placement?.bar.wraps == true,
           until.map({ now < $0 }) ?? true {
            interaction.hover(nil, at: now)
        } else {
            interaction.hover(target, at: now)
        }
        if let preparationDue, now >= preparationDue, let item = interaction.preparation?.target {
            preparePreview(item, sample: sample, display: display, point: point)
        }
        if case let .preview(item, _) = interaction {
            if drawerFrame == nil {
                guard item == target else { closeDrawer(); return .milliseconds(120) }
                switch item {
                case let .application(app):
                    guard let sample, let display,
                          let area = DockPreviewArea(dock: sample.dock, display: display,
                                                     control: visibleBarRegion, tile: sample.hoveredFrame)
                    else { closeDrawer(); return .milliseconds(120) }
                    showAppPreview(app, in: area, anchor: sample.hoveredFrame?.center ?? point, main: main,
                                   tile: sample.hoveredFrame)
                    if drawerFrame != nil { previewDisplay = display }
                case let .desktop(id):
                    guard let index = bar?.items.firstIndex(where: { $0.id == id }),
                          let center = placement?.desktopCenter(at: index, in: barNavigation?.viewport),
                          let frame = placement?.desktopPreview(at: center,
                              size: .init(width: 288, height: DesktopPreviewCard.height)) else { closeDrawer(); return .milliseconds(120) }
                    showDesktopPreview(id, frame: frame, main: main)
                    if drawerFrame != nil { previewDisplay = barDisplay }
                }
            }
        } else if drawerFrame != nil {
            retireDrawer()
        }
        return changed ? .milliseconds(40) : nextDockCheck(at: now)
    }

    /// When to prepare the preview of the target under the pointer. Nil once
    /// that is done, so a failed read is not repeated.
    private var preparationDue: ContinuousClock.Instant? {
        guard let next = interaction.preparation, prepared?.target != next.target else { return nil }
        return pointerRest.reaches(DockCompanionInteraction<HoverTarget>.crossing).map { max($0, next.at) } ?? next.at
    }

    /// Use the rest of the dwell. The read of the windows and the pictures of
    /// the cards that will be in view start now. The panel takes them over.
    private func preparePreview(_ item: HoverTarget, sample: DockCompanionObserver.Sample?, display: DisplaySnapshot?,
                                point: BTPoint) {
        let revision = model.savedLayoutInventoryRevision
        var source: WorkspaceObservation?
        var pictures: WindowThumbnails?
        switch item {
        case let .application(app):
            source = model.observeWorkspace(includeRemote: switching.remote, app: app)
            guard let source, let sample, let display,
                  let area = DockPreviewArea(dock: sample.dock, display: display, control: visibleBarRegion,
                                             tile: sample.hoveredFrame) else { break }
            bindings.reconcile(source.desktop)
            let rows = switchingRows(source, app: app, loadMetadata: false).rows
            pictures = makeThumbnails(source, rows, true)
            let layout = DockWindowPreviewLayout(in: area, anchor: sample.hoveredFrame?.center ?? point,
                windowCount: rows.count, pictures: true, axis: switching.previewAxis,
                scale: switching.previewSize.scale, style: switching.previewStyle, tile: sample.hoveredFrame)
            pictures?.prepare(rows.prefix(layout?.visibleCount ?? 0).map(\.id))
        case let .desktop(id):
            source = model.observeWorkspace()
            guard let source, let bar, let content = DesktopPreviewContent(id, bar: bar, source: source) else { break }
            let rows = WorkspaceRows(source, bindings: bindings, members: content.members, loadMetadata: false).rows
            pictures = makeThumbnails(source, rows, false)
            pictures?.prepare(rows.map(\.id))
        }
        prepared = PreparedPreview(target: item, source: source, thumbnails: pictures, revision: revision)
    }

    /// The prepared read, or a new one if there is none, or if a window or
    /// the desktop changed since.
    private func openingPreview(_ item: HoverTarget, read: () -> WorkspaceObservation?)
        -> (source: WorkspaceObservation, thumbnails: WindowThumbnails?)? {
        let ready = prepared
        prepared = nil
        if let ready, ready.target == item, let source = ready.source, model.isWorkspaceCurrent(source.generation),
           ready.revision == model.savedLayoutInventoryRevision, source.bindingRevision == model.workspaceBindingRevision {
            return (source, ready.thumbnails)
        }
        ready?.thumbnails?.close()
        return read().map { ($0, nil) }
    }

    /// Every way out of a hover passes here: the pointer leaves or moves to
    /// another target, the Dock or a permission goes away, a panel opens.
    private func dropPreparedPreview() {
        guard let prepared else { return }
        switch interaction {
        case let .dwelling(target, _) where target == prepared.target: return
        case let .preview(target, _) where target == prepared.target: return
        default:
            prepared.thumbnails?.close()
            self.prepared = nil
        }
    }

    private func keepsPreview(at point: BTPoint) -> Bool {
        if previewMenuIsOpen || panels.drawerHasKeyboard { return true }
        if let previewLayout { return previewLayout.keepsPointer(at: point) }
        return drawerFrame?.contains(point) == true
    }

    private func nextDockCheck(at now: ContinuousClock.Instant) -> Duration {
        if railIsHeld, !holdsRail {
            railIsHeld = false
            edgeUntil = now + .milliseconds(220)
        }
        if edgeUntil != nil { return .milliseconds(40) }
        if let deadline = [interaction.deadline, preparationDue].compactMap({ $0 }).min() {
            return min(.milliseconds(40), max(.milliseconds(1), now.duration(to: deadline)))
        }
        if case .preview = interaction { return .milliseconds(55) }
        if interaction == .closed, let delay = dockSchedule.idleDelay(at: now),
           observer.wakeOnMovement({ [weak self] in self?.startDockChecks() }) {
            return delay
        }
        return .milliseconds(115)
    }

    /// Nil while a bar on its own edge leaves. Nothing has to avoid it then.
    private var visibleBarRegion: BTRect? {
        if placement?.anchor == .screenEdge, barSlide.destination == 1 { return nil }
        return visibleBarRegion(for: placement, snapshot: bar)
    }

    /// The sample can move the bar before it is installed. Use its visible
    /// handle for both the preview position and the overlap check.
    private func visibleBarRegion(for position: DockCompanionPlacement?, snapshot: DesktopBarSnapshot?) -> BTRect? {
        position.flatMap { shownRegion(for: $0, snapshot: snapshot) }
    }

    private func shownRegion(for position: DockCompanionPlacement, snapshot: DesktopBarSnapshot?) -> BTRect? {
        if switching.barFolded, !foldIsClosing, let handle = position.foldedControl(showsNumber: snapshot?.items.contains(where: \.current) == true) {
            return handle
        }
        return position.control
    }

    private func moveBar(main: NSRect) {
        guard let position = placement else { return }
        guard let drawn = drawnBar(position, snapshot: bar) else {
            panels.parkControl()
            return
        }
        if !panels.moveControl(frame: CoordinateConverter.toAppKit(drawn.visible, mainScreenFrame: main),
                               contentFrame: CoordinateConverter.toAppKit(drawn.content, mainScreenFrame: main),
                               interactive: barTakesClicks, holdsClicks: barHoldsClicks, opacity: barOpacity(for: position)) {
            panels.parkControl()
            barAppearance = nil
        }
    }

    /// Grow the hit region before expanding. Shrink it after the last
    /// animated frame so the folded panel cannot intercept desktop clicks.
    func setBarFolded(_ folded: Bool) {
        guard switching.showsChevron, switching.barFolded != folded, dockSlide == nil else { return }
        closeDrawer()
        panels.endBarKeyboard()
        barNavigation?.reset(current: bar?.items.firstIndex(where: \.current) ?? 0)
        switching.barFolded = folded
        foldIsClosing = folded && placement != nil
        defaults?.set(folded, forKey: Self.foldedKey)
        if !folded {
            ignoreRestingPointer()
            if let main = NSScreen.screens.first?.frame { moveBar(main: main) }
        }
    }

    /// The cell with room for a name. That is the current desktop, if it has a
    /// name. A bar that the pointer holds keeps its frame instead. Its wide
    /// cell goes to the current desktop, with or without a name, unless that
    /// would put another cell under the pointer.
    private func wideCell(in snapshot: DesktopBarSnapshot?, edge: DockCompanionPlacement.Edge, display: DisplayID,
                          main: NSRect) -> Int? {
        let current = snapshot?.items.firstIndex(where: \.current)
        let point = CoordinateConverter.pointToTopLeft(readPointer(), mainScreenFrame: main)
        keepsBarFrame = (holdingRetreatingDock || keepsBarFrame && !releasesBarFrame(at: point))
            && placement?.edge == edge && placement?.displayID == display && bar?.navigation.order == snapshot?.navigation.order
        guard keepsBarFrame, let placement, let current else {
            return current.flatMap { snapshot?.items[$0].name == nil ? nil : $0 }
        }
        var cells = placement.bar.cellLengths
        guard placement.bar.showsName, cells.indices.contains(current),
              let wide = cells.indices.max(by: { cells[$0] < cells[$1] }) else { return nil }
        guard let pointed = placement.desktopIndex(at: point) else { return current }
        cells.swapAt(wide, current)
        let start = placement.barContent.minX + DesktopBarMetrics.inset + cells.prefix(pointed).reduce(0, +)
        return point.x >= start && point.x < start + cells[pointed] ? current : wide
    }

    /// Nothing uses the bar any more, and it is not on its way out.
    private func releasesBarFrame(at point: BTPoint) -> Bool {
        interaction == .closed && barSlide.destination == 0 && visibleBarRegion?.contains(point) != true
    }

    func placeDesktopBar(dock: BTRect, main: NSRect, refresh: Bool, tile: BTRect? = nil,
                         showingBar: Bool = true, parked: Bool = false) -> Bool {
        let tile = drawerFrame == nil ? tile : (previewLayout == nil ? lastTile : tile ?? lastTile)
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
            snapshot = showingBar ? observation.flatMap {
                DesktopBarSnapshot(display: display, observation: $0, bindings: bindings,
                                   sessions: model.desktopBarSessions(on: display.id), thumbnails: barStyle == .thumbnails,
                               emptyDesktops: model.emptyDesktops)
            } : nil
        }
        let named = wideCell(in: snapshot, edge: edge, display: display.id, main: main)
        let position = showingBar ? DockCompanionPlacement(dock: dock, edge: edge, display: display,
            desktopCount: snapshot?.items.count ?? 0, style: barStyle, namedIndex: named,
            customThickness: switching.customThickness, tile: tile, showsChevron: switching.showsChevron,
            preferred: switching.barPlacement.dockEnd,
            previous: barDisplay?.id == display.id && placement?.edge == edge && barPlacementInUse == switching.barPlacement
                ? placement?.anchor : nil,
            overflow: switching.barOverflow) : nil
        barPlacementInUse = switching.barPlacement
        if !showingBar {
            switching.barNotice = nil
        } else if snapshot == nil && barStyle != .compact {
            switching.barNotice = Self.orderNotice()
        } else if position?.anchor == .handle {
            switching.barNotice = "The Dock fills this edge. Use the side button to open the list or Control-click for grid."
        } else if position?.bar.style != barStyle {
            switching.barNotice = "There isn’t enough room for this style on the current display. Try a smaller Dock."
        } else {
            switching.barNotice = nil
        }
        guard position != nil || hoverApps else { return false }
        if position != nil, placement == nil { barSlide.jump(to: parked ? 1 : 0); barLeftAt = nil }
        let tileOnly = lastDock == dock && lastTile != tile && barDisplay == display
        if tileOnly, let tile, snapshot?.navigation == bar?.navigation {
            followAppPreview(tile, dock: dock, display: display,
                             region: visibleBarRegion(for: position, snapshot: snapshot), main: main)
        }
        lastDock = dock
        lastTile = tile
        barDisplay = display
        let appearance = model.configuration.overlayAppearance
        // A full Dock can grow into a preview even when neither geometry
        // has room for the bar. Retire that preview before reusing the bar.
        // Magnification alone must not restart a dwell or make us read
        // the same empty app again. Keep real Dock and topology checks.
        let orderChanged = snapshot?.navigation != bar?.navigation
        switch interaction {
        case .preview:
            // The preview keeps its place next to a Dock that leaves or
            // returns. Only real overlap moves it out of the way.
            if orderChanged, case .preview(.desktop, _) = interaction { previewIsStale = true }
            closeOverlappedDrawer(dock: dock, region: visibleBarRegion(for: position, snapshot: snapshot))
        case .drawer:
            if orderChanged || position?.control != placement?.control || position?.bar != placement?.bar
                || drawerFrame?.intersection(dock) != nil { closeDrawer() }
        case .closed, .dwelling:
            if (!tileOnly && position != placement) || orderChanged || drawerFrame?.intersection(dock) != nil {
                closeDrawer()
            }
        }
        // A change in drawer clearance alone never rebuilds the visible bar.
        if tileOnly, position?.control == placement?.control, position?.bar == placement?.bar,
           snapshot == bar, barAppearance == appearance, !barChangedDesktop {
            placement = position
            return true
        }
        return installBar(position, snapshot: snapshot, main: main)
    }

    @discardableResult
    private func installBar(_ position: DockCompanionPlacement?, snapshot: DesktopBarSnapshot?,
                            main: NSRect) -> Bool {
        // The number of a click that waits stays lit while the desktops are read.
        let snapshot = keptDesktop.flatMap { snapshot?.arriving(at: $0.id) } ?? snapshot
        let appearance = model.configuration.overlayAppearance
        defer { barChangedDesktop = false }
        guard position != placement || snapshot != bar || barAppearance != appearance else {
            if barChangedDesktop { panels.returnControl() }
            return true
        }
        if position?.bar != placement?.bar || position?.edge != placement?.edge || bar?.navigation != snapshot?.navigation {
            panels.endBarKeyboard()
            panels.forgetHeldClick()
            if let current = snapshot?.items.firstIndex(where: \.current), position?.bar == placement?.bar,
               position?.edge == placement?.edge, bar?.navigation.order == snapshot?.navigation.order {
                barNavigation?.follow(current: current)
            } else { barNavigation = nil }
        }
        placement = position
        bar = snapshot
        barAppearance = appearance
        guard let position else { panels.hideControl(); return true }
        if position.bar.overflows, barNavigation == nil {
            barNavigation = DesktopBarNavigation(position, current: snapshot?.items.firstIndex(where: \.current) ?? 0) { [weak self] in
                guard let self else { return }
                if interaction != .closed { closeDrawer() }
            }
        }
        let control = FoldableDesktopBar(placement: position, items: snapshot?.items ?? [],
            appearance: appearance, finish: switching.barFinish,
            collapsed: Binding(get: { [weak self] in self?.switching.barFolded == true },
                               set: { [weak self] in self?.setBarFolded($0) }),
            visit: { [weak self] id in
                if let snapshot { self?.chooseDesktop(id, from: snapshot) }
            }, open: { [weak self] grid in
                guard let self, !switching.barFolded || position.chevronFrame == nil, barHasActions,
                      placement?.displayID == position.displayID, placement?.control == position.control else { return }
                panels.endBarKeyboard()
                toggleDrawer(grid: grid)
            }, navigation: barNavigation, requestKeyboard: { [weak self] in
                guard let self, !suspended, !secureInputEnabled(), !switching.barFolded, barHasActions,
                      placement?.control == position.control, bar?.navigation == snapshot?.navigation else { return false }
                return panels.requestBarKeyboard()
            }, finishKeyboard: { [weak self] in self?.panels.endBarKeyboard() }, didSettle: { [weak self] folded in
                guard let self else { return }
                foldIsClosing = false
                guard folded, switching.barFolded, placement?.control == position.control,
                      placement?.chevronFrame == position.chevronFrame,
                      let screen = NSScreen.screens.first else { return }
                moveBar(main: screen.frame)
            })
        // New content can arrive in the middle of a slide. Draw it where
        // the bar is, not where the bar will rest.
        let drawn = drawnBar(position, snapshot: snapshot)
        panels.showControl(frame: CoordinateConverter.toAppKit(drawn?.content ?? position.control, mainScreenFrame: main),
                           visible: drawn.map { CoordinateConverter.toAppKit($0.visible, mainScreenFrame: main) },
                           content: AnyView(control), interactive: barTakesClicks, holdsClicks: barHoldsClicks,
                           parked: drawn == nil, opacity: barOpacity(for: position),
                           cornerRadius: position.bar.cornerRadius)
        return true
    }

    /// A Dock hover is passive. It can't own an Option release like the key
    /// panel can. Require a new, unmodified click instead of queuing a close.
    @discardableResult
    func actOnDockWindow(_ action: WindowSwitcherAction, id: WindowID, revision: UInt64,
                         modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) -> Bool {
        guard let data = drawerRows, data.source.inventory.revision == revision,
              drawerFrame != nil, picker == nil, !suspended, !secureInputEnabled(),
              !modifiers.contains(.option), model.isWorkspaceCurrent(data.source.generation),
              data.rows.contains(where: { $0.id == id && $0.canCloseOrMinimize }) else { return false }
        closeDrawer()
        return model.performSwitcherAction(action, on: id, from: data.source)
    }

    func showDockWindowMenu(_ id: WindowID, revision: UInt64) {
        guard let data = drawerRows, data.source.inventory.revision == revision, picker == nil,
              let row = data.rows.first(where: { $0.id == id }) else { return }
        showWindowMenu(row, from: data.source) { [weak self] choice in
            guard let self else { return }
            switch choice {
            case .focus: choose(id, from: data.source)
            case let .window(action):
                if !actOnDockWindow(action, id: id, revision: revision) { NSSound.beep() }
            case .place, .application:
                closeDrawer()
                finishWindowMenu(choice, on: id, from: data.source)
            }
        }
    }

    func showAppPreview(_ app: String, in area: DockPreviewArea, anchor: BTPoint, main: NSRect, tile: BTRect? = nil,
                        holding pointer: BTPoint? = nil) {
        previewLayout = nil
        guard let handed = openingPreview(.application(app), read: {
            model.observeWorkspace(includeRemote: switching.remote, app: app)
        }) else { closeDrawer(); return }
        let source = handed.source
        // Own the pictures now, so every way out below also closes them.
        thumbnails = handed.thumbnails
        bindings.reconcile(source.desktop)
        let data = switchingRows(source, app: app)
        drawerRows = data
        let other: () -> Void = { [weak self] in self?.showPanelMenu(.preview(app: app), from: source) }
        let frame: BTRect
        let view: AnyView
        if data.rows.isEmpty {
            let choices = model.otherWindows(from: source, app: app, includeRemote: switching.remote)
            guard !choices.isEmpty else {
                closeDrawer()
                emptyDockApp = app
                return
            }
            let labels = OtherWindow.labels(choices, displayName: panelDisplayName())
            let actions = OtherWindowActions(labels: labels) {
                [weak self] index in
                guard let self, choices.indices.contains(index), !suspended, opening == nil,
                      drawerRows?.source.inventory.revision == source.inventory.revision,
                      !secureInputEnabled(), model.isWorkspaceCurrent(source.generation) else { return }
                closeDrawer()
                chooseOtherWindow(choices[index], generation: source.generation)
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
                let labels = OtherWindow.labels(choices, displayName: panelDisplayName())
                for (choice, label) in zip(choices, labels) {
                    guard case let .minimized(window, _, _, _) = choice else { continue }
                    restores[window.id] = choice
                    windows.append(.init(id: window.id, appName: label.detail, title: label.title,
                                         icon: label.image.map { Image(nsImage: $0) }, isRestore: true))
                }
            }
            thumbnails = thumbnails ?? makeThumbnails(source, data.rows, true)
            guard var layout = DockWindowPreviewLayout(in: area, anchor: anchor, windowCount: windows.count,
                pictures: thumbnails != nil, axis: switching.previewAxis, scale: switching.previewSize.scale,
                style: switching.previewStyle, tile: tile) else {
                closeDrawer()
                return
            }
            if let pointer { layout = layout.holding(pointer, in: area) }
            thumbnails?.keep(only: data.rows.prefix(layout.visibleCount).map(\.id))
            previewLayout = layout
            frame = layout.frame
            view = AnyView(DockWindowPreview(layout: layout, windows: windows, thumbnails: thumbnails,
                requestKeyboard: { [weak self] in
                    guard let self, drawerRows?.source.inventory.revision == source.inventory.revision,
                          !suspended, !secureInputEnabled(), model.isWorkspaceCurrent(source.generation)
                    else { return false }
                    return panels.requestDrawerKeyboard { [weak self] in self?.closeDrawer() }
                },
                otherWindows: other, windowAction: { [weak self] action, id in
                    if self?.actOnDockWindow(action, id: id, revision: source.inventory.revision) == false {
                        NSSound.beep()
                    }
                }, windowMenu: { [weak self] id in
                    self?.showDockWindowMenu(id, revision: source.inventory.revision)
                }, focus: { [weak self, restores] id in
                    guard let self, !suspended, opening == nil, !secureInputEnabled(),
                          drawerRows?.source.inventory.revision == source.inventory.revision,
                          model.isWorkspaceCurrent(source.generation) else { return }
                    if let choice = restores[id] {
                        closeDrawer()
                        chooseOtherWindow(choice, generation: source.generation)
                    } else {
                        choose(id, from: source)
                    }
                }).id(source.inventory.revision))
        }
        drawerFrame = frame
        previewArea = area
        previewAnchor = anchor
        panels.showDrawer(frame: CoordinateConverter.toAppKit(frame, mainScreenFrame: main),
                          content: AnyView(view.dockGlass(model.configuration.overlayAppearance, finish: switching.barFinish)
                              .clippedToPanel()
                              .contentShape(RoundedRectangle(cornerRadius: DetachedSearchGeometry.radius, style: .continuous))),
                          edge: area.edge)
    }

    private func showDesktopPreview(_ id: NativeSpaceID, frame: BTRect, main: NSRect) {
        let handed = openingPreview(.desktop(id)) { model.observeWorkspace() }
        thumbnails = handed?.thumbnails
        guard let bar, let source = handed?.source,
              let picture = DesktopPreviewContent(id, bar: bar, source: source, hiddenApps: hasHiddenApps) else {
            closeDrawer()
            dockSchedule.invalidateTopology()
            return
        }
        let data = WorkspaceRows(source, bindings: bindings, members: picture.members)
        drawerRows = data
        let ids = picture.members.map(\.id)
        thumbnails = thumbnails ?? makeThumbnails(source, data.rows, false)
        thumbnails?.keep(only: ids)
        // A refresh replaces the session under a card that is already open.
        // Its rows do not appear again to ask for their pictures.
        thumbnails?.prepare(ids)
        let card = DesktopPreviewCard(item: picture.item, ids: ids, icons: ids.map { data.icons[$0] },
                                      thumbnails: thumbnails) { [weak self] in
            self?.visitDesktop(id, from: bar)
        }
        drawerFrame = frame
        panels.showDrawer(frame: CoordinateConverter.toAppKit(frame, mainScreenFrame: main),
                          content: AnyView(card.dockGlass(model.configuration.overlayAppearance, finish: switching.barFinish).clippedToPanel()),
                          edge: placement?.edge ?? .bottom)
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
        func reportChanged() {
            report(changed, title: "The desktop or layout changed", detail: "Choose the layout again.", on: display)
        }
        guard available() else { reportChanged(); return }
        if let owners = routes.destinations[layout.file],
           let prompt = routes.prompt(for: layout, screenName: panelDisplayName()) {
            let answer = present(prompt)
            guard answer == .alertFirstButtonReturn || answer == .alertThirdButtonReturn else { return }
            guard available() else { reportChanged(); return }
            if answer == .alertFirstButtonReturn {
                guard owners.indices.contains(prompt.selection) else { return }
                let selected = owners[prompt.selection]
                guard selected.desktop != routes.target else { return }
                if selected.desktop == selected.origin {
                    guard let session = model.desktopBarSessions(on: selected.desktop.displayID)
                        .first(where: { $0.id == selected.session }),
                          let members = model.savedLayoutApplier?.activeLayoutWindows(for: session),
                          focusVisibleDesktop(selected.desktop, from: source, members: members) else {
                        report("The layout is visible, but no matching window could be focused.",
                               title: "No matching window could be focused", detail: "The layout is already visible.",
                               kind: .warning, on: selected.desktop.displayID)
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
            let answer = ask(prompt)
            if answer == .alertThirdButtonReturn, !apps.isEmpty {
                guard available() else { reportChanged(); return }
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
        showDrawer(frame: placement.drawerBounds(reserving: DockDrawerSearch.space),
                   anchorY: placement.toolsCenter.y, grid: grid)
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
                let name = entry?.customName ?? "Desktop \(index + 1)"
                let here = space == navigation.current
                workspaces.append(.init(id: "desktop-\(space.rawValue)", title: name + (here ? " ✓" : " ↗"),
                                        verb: here ? "Current desktop" : "Visit desktop", number: index + 1,
                                        caption: entry?.customName, current: here) { [weak self] in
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

    /// The modes of the desktop that this display shows.
    func modeActions(on display: DisplayID, source: WorkspaceObservation) -> [DockCompanionDrawer.Action] {
        let target = CommandTarget.desktopBar(display)
        return LayoutMode.availableModes.map { mode in
            let current = model.commands.isOn(.mode(mode), target) == true
            return .init(id: AppCommand.mode(mode).id, title: mode.title + (current ? " ✓" : ""), mode: mode,
                         verb: current ? "Current mode" : "Use", caption: mode.title,
                         badge: current ? "checkmark.circle.fill" : nil, current: current) { [weak self] in
                guard let self else { return }
                closeDrawer()
                // The desktop changed while the drawer was open, so the choice was for another one.
                guard model.isWorkspaceCurrent(source.generation) else { return }
                if !current { model.commands.perform(.mode(mode), target) }
            }
        }
    }

    /// The Saved Layouts for the drawer of one display.
    func layoutActions(on display: DisplayID, source: WorkspaceObservation) -> [DockCompanionDrawer.Action] {
        guard model.savedLayoutsEnabled, let observation = source.desktop,
              let routes = layoutRoutes(display: display, observation: observation) else { return [] }
        let file = bindings.entry(for: routes.target)?.defaultLayoutFile
        return model.savedLayoutActions.entries.map { layout in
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
        thumbnails = grid ? nil : model.thumbnails(for: source, rows: data.rows)
        var view = DockCompanionDrawer(windows: data.drawer, workspaces: workspaces,
            savedLayouts: layoutActions(on: placement.displayID, source: source),
            modes: modeActions(on: placement.displayID, source: source), thumbnails: thumbnails, grid: grid, otherWindows: { [weak self] in
                self?.showPanelMenu(.drawer, from: source)
            }, focus: { [weak self] id in self?.choose(id, from: source) })
        if grid, workspaces.contains(where: { $0.current }) {
            view.addDesktop = { [weak self] in
                guard let self, drawerRows?.source.inventory.revision == source.inventory.revision,
                      !secureInputEnabled(), model.isWorkspaceCurrent(source.generation) else { return }
                closeDrawer()
                addDesktop(display: placement.displayID)
            }
        }
        view.search = drawerSearch
        view.changePresentation = { [weak self] in
            guard let self, interaction == .drawer, !suspended, !secureInputEnabled(), drawerGrid == grid,
                  drawerRows?.source.inventory.revision == source.inventory.revision,
                  model.isWorkspaceCurrent(source.generation) else { return }
            toggleDrawer(grid: !grid)
        }
        view.toggleSearch = { [weak self] in
            guard let self, interaction == .drawer, !suspended, !secureInputEnabled(),
                  drawerRows?.source.inventory.revision == source.inventory.revision,
                  model.isWorkspaceCurrent(source.generation) else { return }
            if drawerSearch.showsField {
                drawerSearch.collapse()
            } else if panels.beginDrawerSearch(drawerSearch.presentation) {
                drawerSearch.showsField = true
            }
        }
        view.prepareSearch()
        let fitted = placement.fittedDrawer(in: frame, contentHeight: view.contentHeight, anchorY: anchorY)
        drawerFrame = fitted
        let rect = CoordinateConverter.toAppKit(fitted, mainScreenFrame: main)
        let surface = DockDrawerSurface(drawer: view, search: drawerSearch, size: rect.size,
            appearance: model.configuration.overlayAppearance, finish: switching.barFinish) { [weak self] in
                guard let self, interaction == .drawer, !drawerSearch.showsField else { return }
                panels.endDrawerSearch()
            }
        panels.showDrawer(frame: rect, content: AnyView(surface), edge: placement.edge,
                          onDismiss: { [weak self] in self?.closeDrawer() })
    }
}

/// All ambiguous positions share one review. The diagrams use the same
/// normalized geometry as Saved Layouts. Window titles live only in this view.
private struct WorkspaceMatchList: View {
    let document: SavedLayoutDocument
    let review: WorkspaceRestoration.MatchReview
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
                    if let ids = review.candidates[slot] {
                        let available = review.options(for: slot, selections: selections)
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
                                        Text([row.displayTitle, row.workspaceLabel].filter { !$0.isEmpty }.joined(separator: " · "))
                                            .tag(Optional(row.id))
                                            .disabled(!available.contains(row.id))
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

// MARK: - All connected desktops

extension WorkspaceRuntime {
    typealias SetupProblem = WorkspaceSetupCapture.Problem

    enum SetupCommand {
        case save(WorkspaceContinuitySettings?)
        case restore
    }

    var setupFileIsCurrent: Bool { store?.isCurrent() == true }

    func setRestoreOnLaunch(_ choice: RestoreOnLaunch) {
        let current = setup.choiceWhileUnreadable ?? setup.restoreOnLaunch
        guard choice != current, !setup.busy,
              choice == .off || (keepsWorkspaces && setup.hasExplicitSave && setupFileIsCurrent) else { return }
        guard choice != .last || setup.saveID != nil else { return }
        launchReview.cancel()
        choice.save(in: defaults, saveID: setup.saveID)
        setup.restoreOnLaunch = RestoreOnLaunch.read(defaults, saveID: setup.saveID)
        if setup.choiceWhileUnreadable != nil { setup.choiceWhileUnreadable = setup.restoreOnLaunch }
    }

    func cancelSetup() {
        guard setup.busy else { return }
        navigation?.cancel()
        dialog?.finish(.cancel)
    }

    func saveCurrentSetup(revision: Int, editing: WorkspaceContinuitySettings?) -> String? {
        beginSetup(.save(editing), revision: revision, actions: { .init(runtime: self) })
    }

    func restoreSetup(revision: Int, launch: WorkspaceLaunchApproval? = nil) -> String? {
        beginSetup(.restore, revision: revision, launch: launch, actions: {
            var actions = WorkspaceRestoration.Actions(runtime: self)
            actions.launchDisplay = { [model] in model.workspaceLaunchDisplay() }
            return actions
        })
    }

    /// Both Settings and the menu enter here. The visible revision is part
    /// of the click. Never substitute a newer save under an open menu.
    func beginSetup(_ command: SetupCommand, revision: Int, launch: WorkspaceLaunchApproval? = nil,
                    actions makeActions: () -> WorkspaceRestoration.Actions,
                    launcher: any PaneApplicationLaunching = WorkspacePaneApplicationLauncher()) -> String? {
        let started = launch?.acceptedAt ?? ProcessInfo.processInfo.systemUptime
        let actions = makeActions()
        guard actions.inputIsQuiet(started) else {
            return "Finish typing or using a secure field, then try again."
        }
        guard !setup.busy, !suspended, navigation == nil, opening == nil, picker == nil,
              dialog == nil, model.canRememberWorkspaceChanges else {
            return "Finish switching desktops or arranging windows, then try again."
        }
        guard setup.revision == revision, let store, store.isCurrent() else {
            return "The saved setup changed. Reload your workspaces before continuing."
        }
        guard let live = model.workspaceTopology(),
              let map = WorkspaceSetupMap(screens: model.workspaceDisplays(), observation: live),
              let display = map.screens.first?.id, let source = model.observeWorkspace(includeRemote: false),
              let verified = source.desktop, map.agrees(with: verified) else {
            return "Check that each display has its own desktops and shows a regular desktop."
        }
        if let launch {
            guard launch.revision == revision, canRestoreOnLaunch(launch.choice, revision: revision),
                  model.isWorkspaceCurrent(launch.generation), source.generation == launch.generation,
                  WorkspaceSetupMap.sameDisplays(launch.map.screens, map.screens), launch.map.agrees(with: verified),
                  store.isCurrent(), actions.inputIsQuiet(started), !Task.isCancelled else {
                return "The setup or desktop changed, or you took over. Check Workspaces before restoring."
            }
        }
        let before = bindings
        var next = before
        next.reconcile(live)
        guard next.connectExisting(reservations, in: map) else {
            return "Two workspaces point to the same desktop. Check the workspace names and display order."
        }
        let saving: Bool
        switch command {
        case .save(let draft):
            saving = true
            if let draft, draft.hasChanges {
                guard draft.navigation == map.navigation[draft.desktop.displayID],
                      draft.entry == next.entry(for: draft.desktop), draft.alreadySaved == keepsWorkspaces,
                      draft.canKeepNumber || !draft.trimmedName.isEmpty,
                      draft.nameProblem == nil, draft.trimmedName.utf8.count <= 256,
                      let position = map.items.first(where: { $0.desktop == draft.desktop }),
                      let id = next.assignWorkspace(name: draft.trimmedName, to: draft.desktop, observation: live,
                                                    selection: draft.navigation, displayNumber: position.displayNumber) else {
                    return "Check this desktop and its workspace name before saving."
                }
                next.setDefaultMode(draft.defaultMode, for: id)
                if draft.defaultFile != draft.entry?.defaultLayoutFile,
                   !next.setDefault(draft.defaultFile, for: id, library: Set(model.savedLayoutActions.entries.map(\.file))) {
                    return "Choose an available Saved Layout before saving."
                }
            }
        case .restore:
            guard setup.summary != nil else { return "Save your setup first." }
            saving = false
        }
        if launch?.canStart() == false { return WorkspaceLaunchReview.timeoutMessage }
        loginTask?.cancel()
        cancelVisit()
        cancel()
        setup.busy = true
        setup.problem = nil
        setup.progress = saving ? "Checking all desktops…" : "Checking the saved setup…"
        suspended = true
        navigation = Task { [weak self] in
            guard let self else { return }
            defer {
                suspended = false
                navigation = nil
                setup.busy = false
                dockSchedule.invalidateTopology()
            }
            let message: String
            let succeeded: Bool
            var operation: WorkspaceSetupRestore?
            do {
                try Task.checkCancellation()
                if saving {
                    let capture = WorkspaceSetupCapture(runtime: self, map: map, staged: next, actions: actions,
                                                        generation: source.generation, since: started)
                    let draft = try await capture.collect()
                    let connected = Set(map.items.map(\.slot.display))
                    let emptied = next.catalog.entries.filter { entry in
                        guard memories[entry.id] != nil else { return false }
                        if let desktop = next.desktop(for: entry.id) { return draft[desktop]?.ids.isEmpty == true }
                        guard setupModes[entry.id] != nil, let position = reservations[entry.id] else { return false }
                        return connected.contains(position.display)
                    }
                    if !emptied.isEmpty {
                        try await capture.confirmEmptyReplacement(of: draft, workspaces: emptied.map(\.name))
                    }
                    try Task.checkCancellation()
                    guard setup.revision == revision, before.catalog.entries == bindings.catalog.entries,
                          before.catalog.entries.allSatisfy({ before.desktop(for: $0.id) == bindings.desktop(for: $0.id) }),
                          WorkspaceSetupMap.sameDisplays(map.screens, model.workspaceDisplays()),
                          let final = model.workspaceTopology(),
                          map.agrees(with: final) else {
                        throw SetupProblem("The workspaces changed. Check your displays and save again.")
                    }
                    try saveVerifiedSetup(draft, map: map, staged: next, live: final) { capture.inputIsQuiet }
                    message = "Setup saved. \(setup.summary ?? "")"
                } else {
                    guard setup.revision == revision, actions.inputIsQuiet(started), setupFileIsCurrent,
                          let topology = model.workspaceTopology(), map.agrees(with: topology) else {
                        throw SetupProblem("The setup or displays changed. Try Restore Setup again.")
                    }
                    // Scheduling and the last topology read can both stall.
                    // The queue owns the busy flags now. Check the original
                    // launch authority before changing bindings or the marker.
                    if let launch {
                        guard WorkspaceSetupMap.sameDisplays(launch.map.screens, model.workspaceDisplays()),
                              launch.map.agrees(with: topology), model.isWorkspaceCurrent(launch.generation),
                              model.canRememberWorkspaceChanges, setupFileIsCurrent, actions.inputIsQuiet(started),
                              launchChoiceIsCurrent(launch.choice, revision: launch.revision),
                              launch.reviewed || (launch.choice == .last && !launchNeedsReview),
                              !Task.isCancelled else {
                            throw SetupProblem("The setup or desktop changed, or you took over. Check Workspaces before restoring.")
                        }
                        guard launch.canStart() else { throw SetupProblem(WorkspaceLaunchReview.timeoutMessage) }
                    }
                    bindings = next
                    let run = WorkspaceSetupRestore(runtime: self, map: map, actions: actions, launcher: launcher,
                        records: workspaceRecords(), approvals: savedLaunchReviews, since: started,
                        requiresAppApproval: launch != nil)
                    operation = run
                    // An interrupted process or uncertain operation must not
                    // start again unattended on the next launch.
                    let guardRelaunch = setup.restoreOnLaunch == .last
                    if guardRelaunch { RestoreOnLaunch.markStarted(in: defaults) }
                    // A finished restore can still report desktops that need attention.
                    defer {
                        if guardRelaunch, run.reachedEnd, !Task.isCancelled { RestoreOnLaunch.markFinished(in: defaults) }
                    }
                    let result = try await run.run()
                    try Task.checkCancellation()
                    message = result
                    setup.revision &+= 1
                }
                succeeded = true
            } catch {
                let detail: String
                if !saving, Task.isCancelled, error is SetupProblem {
                    // A restore may already have started. Keep its check advice.
                    detail = "Restore cancelled. " + error.localizedDescription
                } else if error is CancellationError || (Task.isCancelled && !(error is SetupProblem)) {
                    detail = saving ? "Save cancelled." : "Restore cancelled."
                } else {
                    detail = error.localizedDescription
                }
                let partial = operation?.report ?? ""
                message = partial.isEmpty ? detail : "\(detail) \(partial)"
                succeeded = false
                setup.problem = message
            }
            setup.progress = nil
            model.statusMessage = message
            guard !Task.isCancelled, model.workspaceAvailable else { return }
            model.presentActionResult(succeeded: succeeded, error: message, successMessage: message, displayID: display)
        }
        return nil
    }

    private var savedLaunchReviews: Set<String> {
        Set(defaults?.object(forKey: Self.setupLaunchKey) as? [String] ?? [])
    }

    /// Stage the catalog, snapshots and sign-in positions together. Commit
    /// only after the owner-only file is replaced successfully. An unplugged
    /// display keeps its last save and never lends its slots to another one.
    private func saveVerifiedSetup(_ draft: WorkspaceSetupCapture.Draft, map: WorkspaceSetupMap,
                                   staged: WorkspaceBindings, live: NativeDesktopObservation,
                                   inputIsQuiet: () -> Bool) throws {
        guard let store, store.isCurrent(), draft.count == map.items.count else {
            throw SetupProblem("The setup changed before BetterTile could save it.")
        }
        var next = staged
        var updates: [WorkspaceID: (WorkspaceReservation, WorkspaceSetupCapture.Desktop)] = [:]
        for item in map.items {
            let desktop = item.desktop
            let id: WorkspaceID
            if let existing = next.entry(for: desktop) {
                id = existing.id
            } else {
                guard let assigned = next.assignWorkspace(name: "", to: desktop, observation: live,
                    selection: map.navigation[desktop.displayID], displayNumber: item.displayNumber) else {
                    throw SetupProblem("The desktop map changed before BetterTile could save it.")
                }
                id = assigned
            }
            guard let content = draft[desktop], updates[id] == nil else {
                throw SetupProblem("A desktop could not be verified. Your last save is unchanged.")
            }
            next.setSignInReminder(false, for: id)
            updates[id] = (item.slot, content)
        }
        var updatedMemories = memories
        var updatedModes = setupModes
        var updatedPositions = reservations
        // Save replaces the snapshot for every connected display. Keep a
        // displaced workspace's name and defaults for explicit relinking.
        // Restore alone never removes a previously saved desktop.
        let connected = Set(map.items.map(\.slot.display))
        for (id, slot) in reservations where updates[id] == nil && connected.contains(slot.display) {
            updatedPositions[id] = nil
            if updatedModes.removeValue(forKey: id) != nil {
                updatedMemories[id] = nil
                if let stale = next.catalog.entries.first(where: { $0.id == id }),
                   stale.usesDesktopNumber, stale.defaultMode == nil, stale.defaultLayoutFile == nil {
                    next.remove(id)
                }
            }
        }
        for (id, (slot, desktop)) in updates {
            updatedMemories[id] = try desktop.document.map(WorkspaceContinuityRecovery.init(restoring:))
            updatedModes[id] = desktop.mode
            updatedPositions[id] = slot
        }
        let records = next.catalog.entries.map { entry in
            WorkspaceStore.Record(id: entry.id.rawValue, name: entry.name, defaultLayoutFile: entry.defaultLayoutFile,
                remindAtSignIn: entry.remindAtSignIn, checkpoint: updatedMemories[entry.id]?.capture,
                reservation: updatedPositions[entry.id], followsChanges: nil,
                defaultMode: entry.defaultMode, setupMode: updatedModes[entry.id],
                usesDesktopNumber: entry.usesDesktopNumber ? true : nil)
        }
        let previous = savedLaunchReviews
        let approvals = records.compactMap { record -> String? in
            guard let stamp = record.launchReview,
                  updates[WorkspaceID(rawValue: record.id)] != nil || previous.contains(stamp) else { return nil }
            return stamp
        }
        guard !Task.isCancelled, inputIsQuiet() else { throw CancellationError() }
        guard store.save(records) else {
            throw SetupProblem(store.problem ?? "Couldn’t save the setup. The previous file was kept.")
        }
        bindings = next
        memories = updatedMemories
        reservations = updatedPositions
        setupModes = updatedModes
        automatic.removeAll()
        tracking.removeAll()
        if !keepsWorkspaces {
            RestoreOnLaunch.clear(in: defaults)
            setup.restoreOnLaunch = .off
        }
        keepsWorkspaces = true
        defaults?.set(approvals, forKey: Self.setupLaunchKey)
        defaults?.set(true, forKey: Self.keepKey)
        updateStoredSetup(records, explicitSave: true)
    }

    func restoreEmptyDesktops(_ empty: [SavedLayoutDesktop: WorkspaceDefaultMode],
                              check: () throws -> Void, didRestore: () -> Void) throws -> Int {
        guard let state = model.observeWorkspace(), let live = state.desktop else {
            throw SetupProblem("The empty desktops could not be verified.")
        }
        try check()
        guard model.workspaceReadIsComplete else { throw SetupProblem(model.workspaceReadAdvice()) }
        var count = 0
        let observed = Set(state.windows.map(\.id))
        for (desktop, mode) in empty {
            let ids = Set(live.windowMembership.filter { $0.value.contains(desktop.spaceID) }.map(\.key))
            guard !state.unresolvedPickerSpaces.values.contains(desktop.spaceID),
                  let current = live.currentSpace(on: desktop.displayID), ids.isSubset(of: observed),
                  !state.windows.contains(where: {
                      model.isWorkspaceLayoutWindow($0) && (ids.contains($0.id)
                          || ($0.displayID == desktop.displayID && live.windowMembership[$0.id]?.isEmpty != false))
                  }) else { continue }
            let elsewhere = Set(state.windows.compactMap { window -> WindowID? in
                guard window.displayID == desktop.displayID, let spaces = live.windowMembership[window.id],
                      spaces.count == 1, let owner = spaces.first, owner != desktop.spaceID,
                      live.desktopOrder[desktop.displayID]?.contains(owner) == true,
                      state.unresolvedPickerSpaces[window.id] == nil else { return nil }
                return window.id
            })
            try check()
            if model.restoreEmptyWorkspace(desktop, mode: mode.mode, current: current,
                                           verifiedElsewhere: elsewhere) {
                count += 1
                didRestore()
            }
        }
        return count
    }
}

// MARK: - Commands: what `CommandCenter` needs from the runtime

/// Whether a desktop can be reached. Only `no` is certain.
enum DesktopReach: Equatable {
    case yes, no(String), unknown
}

extension WorkspaceRuntime {
    static let busy = "Finish switching desktops or arranging windows, then try again."

    /// One visit to a desktop is on its way.
    var isVisiting: Bool { (navigation != nil && travelling != nil) || keyActivation != nil }

    /// A visit is on its way, or the keys that interrupted it are down.
    var isTravelling: Bool { isVisiting || stopsNextPress }

    /// False while a desktop settles or a password field has the keys. A
    /// reason from such a moment is out of date soon, so it dims nothing.
    var canCheckDesktops: Bool { !suspended && !secureInputEnabled() && model.workspaceAvailable }

    func stopTravel() {
        navigation?.cancel()
        if keyActivation != nil || interruptedVisit != nil { cancelVisit() }
    }

    /// Starts a visit for a wheel slot or a shortcut.
    func startFromKeys(_ start: () -> Void) {
        startsFromKeys = true
        defer { startsFromKeys = false }
        start()
    }

    func displayUnderPointer() -> DisplayID? {
        guard let main = readScreens().first else { return nil }
        let point = CoordinateConverter.pointToTopLeft(readPointer(), mainScreenFrame: main)
        return PointerDisplay.display(at: point, in: model.connectedDisplays())?.id
    }

    func workspaceEntry(_ id: UUID) -> WorkspaceCatalog.Entry? {
        bindings.catalog.entries.first { $0.id.rawValue == id }
    }

    /// The right-click menu keeps the conditions it always had.
    func problem(_ command: AppCommand, on display: DisplayID?, menu: Bool) -> String? {
        switch command {
        case .action(.saveSetup), .action(.restoreSetup):
            guard model.workspaceAvailable else { return Self.unavailable }
            guard !suspended, !setup.busy else { return Self.busy }
            guard hasWorkspaceStore else { return "Workspaces are not saved on this Mac." }
            return command == .action(.restoreSetup) && setup.summary == nil ? "Save your setup first." : nil
        case .action(.nameDesktop): return model.workspaceDesktop(on: display) == nil ? Self.unavailable : nil
        case .action(.addDesktop):
            guard model.workspaceAvailable else { return Self.unavailable }
            return navigation == nil && (menu || !suspended) ? nil : Self.busy
        case .action(.windowSwitcher), .workspace: break
        default: guard display != nil else { return Self.unavailable }
        }
        if case let .workspace(id) = command {
            guard let entry = workspaceEntry(id) else { return "This workspace no longer exists." }
            guard bindings.desktop(for: entry.id) != nil else { return "This workspace has no desktop." }
        }
        if menu { return nil }
        guard !suspended else { return Self.busy }
        guard !secureInputEnabled() else { return "Finish with the password field, then try again." }
        guard model.workspaceAvailable else { return Self.unavailable }
        switch command {
        case .action(.nextDesktop), .action(.previousDesktop), .desktop: break
        default: return nil
        }
        guard let display, let (_, proof) = model.navigationOrigin(on: display) else { return Self.unknownOrder }
        return Self.problem(command, in: proof)
    }

    private static let unknownOrder = "BetterTile could not verify the desktop order on this display."

    /// What the desktop order alone rules out.
    static func problem(_ command: AppCommand, in order: DesktopNavigation) -> String? {
        guard let current = order.order.firstIndex(of: order.current) else { return unknownOrder }
        switch command {
        case let .desktop(number):
            if number > order.order.count { return "This display has no Desktop \(number)." }
            return number == current + 1 ? "Desktop \(number) is already visible." : nil
        case .action(.nextDesktop): return current + 1 < order.order.count ? nil : "This is the last desktop."
        case .action(.previousDesktop): return current > 0 ? nil : "This is the first desktop."
        default: return nil
        }
    }

    func step(by steps: Int, on display: DisplayID) {
        guard let (_, proof) = model.navigationOrigin(on: display),
              let current = proof.order.firstIndex(of: proof.current) else { reportUnavailable(on: display); return }
        visitDesktop(proof.order[min(max(current + steps, 0), proof.order.count - 1)], expected: proof)
    }

    func visitDesktop(number: Int, on display: DisplayID) {
        guard let (_, proof) = model.navigationOrigin(on: display), proof.order.indices.contains(number - 1) else {
            reportUnavailable(on: display)
            return
        }
        visitDesktop(proof.order[number - 1], expected: proof)
    }

    func openWorkspace(_ id: UUID) {
        if let entry = workspaceEntry(id) { openWorkspace(entry) }
    }

    /// The desktops of one display, with the names of the Desktop Bar.
    func desktopCommands(on display: DisplayID) -> [(command: AppCommand, name: String, isCurrent: Bool)] {
        guard let (_, proof) = model.navigationOrigin(on: display) else { return [] }
        return proof.order.enumerated().map { index, space in
            (.desktop(index + 1), desktopName(space, number: index + 1, on: display), space == proof.current)
        }
    }

    /// The name that the Desktop Bar shows.
    func desktopName(_ space: NativeSpaceID, number: Int, on display: DisplayID) -> String {
        bindings.entry(for: .init(displayID: display, spaceID: space))?.customName ?? "Desktop \(number)"
    }

    /// The destination needs a reachable window.
    /// `reading` answers several desktops from one read of the windows.
    func reach(_ command: AppCommand, on display: DisplayID, in reading: WorkspaceObservation? = nil) -> DesktopReach {
        var display = display, target: NativeSpaceID?
        if case let .workspace(id) = command {
            guard let desktop = workspaceEntry(id).flatMap({ bindings.desktop(for: $0.id) }) else {
                return .no(problem(command, on: display, menu: false) ?? Self.unavailable)
            }
            (display, target) = (desktop.displayID, desktop.spaceID)
        }
        guard let (origin, proof) = model.navigationOrigin(on: display),
              let current = proof.order.firstIndex(of: proof.current) else { return .unknown }
        let index: Int
        switch command {
        case .action(.nextDesktop): index = current + 1
        case .action(.previousDesktop): index = current - 1
        case let .desktop(number): index = number - 1
        case .workspace:
            guard let known = target.flatMap(proof.order.firstIndex) else { return .unknown }
            index = known
        default: return .unknown
        }
        guard proof.order.indices.contains(index) else { return .no(problem(command, on: display, menu: false) ?? Self.unavailable) }
        let reach = model.desktopReach(from: origin, to: proof.order[index], in: reading)
        guard case .no = reach else { return reach }
        return .no(Self.desktopVisitAdvice)
    }

    func nameDesktop(_ expected: SavedLayoutDesktop?, on display: DisplayID?) {
        showContinuity(on: expected?.displayID ?? display, requiring: expected)
    }

    // MARK: Setup

    /// `asking`: the wheel and a shortcut are easy to hit by accident. The
    /// question uses only what is known now and reads no other desktop.
    func startSetup(saving: Bool, revision: Int?, asking: Bool) {
        let revision = revision ?? setup.revision
        if asking {
            guard let prompt = saving ? saveSetupPrompt() : setup.summary.map({
                WorkspaceLaunchReview.makePrompt(summary: $0, asksBeforeOpeningApps: false)
            }) else { return }
            guard ask(prompt) == .alertFirstButtonReturn else { return }
        }
        if let problem = runSetup(saving, revision) { explain(problem) }
    }

    private func saveSetupPrompt() -> WorkspacePrompt {
        let displays = model.workspaceDisplays()
        let desktops = model.workspaceTopology().map { live in
            displays.compactMap { DesktopNavigation(live, display: $0.id)?.order.count }.reduce(0, +)
        } ?? 0
        func count(_ number: Int, _ name: String) -> String { "\(number) \(name)\(number == 1 ? "" : "s")" }
        let now = "Save the windows and modes of \(count(desktops, "desktop")) on \(count(displays.count, "display"))."
        return WorkspacePrompt("Save your current setup?", detail: now + (setup.summary.map { "\nThis replaces: " + $0 } ?? ""),
                               icon: "rectangle.stack", action: "Save")
    }

    // MARK: Desktop Bar

    var desktopBarProblem: String? {
        if switching.dock || model.workspaceAvailable { return nil }
        return model.hasAccessibilityPermission ? "Wait for the desktop to settle" : "Needs Accessibility access"
    }

    var barFoldProblem: String? {
        guard switching.dock else { return "Show the Desktop Bar first." }
        guard switching.showsChevron else { return "Turn on Show chevron in Desktop Bar settings." }
        return dockSlide == nil ? nil : "Wait until the Desktop Bar stops moving."
    }

    /// The last reason, once. Settings shows it while a page is open.
    func takeBarProblem() -> String? {
        defer { switching.problem = nil }
        return switching.problem
    }
}
