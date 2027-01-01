// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import Carbon.HIToolbox
import BetterTileCore
import BetterTileMacOS
import CryptoKit
import os
import Sparkle
import SwiftUI

/// App windows follow normal application stacking. The Accessibility adapter
/// excludes our process independently of window level or desktop mode.
@MainActor
enum ApplicationWindowPresentation {
    static func configure(_ window: NSWindow) {
        window.level = .normal
        window.hidesOnDeactivate = false
        window.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
    }
}

enum BetterTileVariant {
    static var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "BetterTile"
    }

#if DEBUG
    static let configurationDirectoryName = "BetterTile Debug"
    static let siblingBundleIdentifier = "com.lmckarma.BetterTile"
    static let siblingDisplayName = "BetterTile"
#else
    static let configurationDirectoryName = "BetterTile"
    static let siblingBundleIdentifier = "com.lmckarma.BetterTile.debug"
    static let siblingDisplayName = "BetterTile Debug"
#endif
}

#if !DEBUG
@MainActor
@Observable
final class UpdatePresentationModel {
    private static let defaultsKey = "BetterTileAvailableUpdate"

    private let defaults: UserDefaults
    private(set) var state: UpdateIndicatorState

    init(defaults: UserDefaults = .standard, runningBuildVersion: String) {
        self.defaults = defaults
        let stored = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(UpdateIndicatorState.self, from: $0) }
            ?? .idle
        state = UpdateIndicator.restoredState(stored, runningBuildVersion: runningBuildVersion)
        persist()
    }

    func apply(_ event: UpdateIndicatorEvent) {
        state = UpdateIndicator.state(after: event, from: state)
        persist()
    }

    private func persist() {
        guard state != .idle else {
            defaults.removeObject(forKey: Self.defaultsKey)
            return
        }
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
#endif

/// The System, Light or Dark choice for BetterTile's own windows and popups.
enum ColorModePreference: String, CaseIterable, Identifiable {
    static let defaultsKey = "BetterTileAppAppearance"

    case system
    case light
    case dark

    var id: Self { self }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// The application-wide override; nil follows macOS.
    var forcedAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    /// The stored choice. A missing or unrecognised value means System.
    static func stored(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .system
    }

    /// Applies `choice`, or the stored choice when `choice` is nil, to the whole application.
    @MainActor
    static func apply(_ choice: Self? = nil, defaults: UserDefaults = .standard) {
        NSApp.appearance = (choice ?? stored(in: defaults)).forcedAppearance
    }
}

extension AppIconStyle {
    @MainActor
    var image: NSImage? { Bundle.main.image(forResource: resourceName) }

    /// Applies `style`, a pick in Settings or Reset, or the saved choice when `style` is nil (launch).
    /// Returns false only when a needed Finder icon write fails.
    @MainActor
    @discardableResult
    static func apply(
        _ style: Self? = nil,
        defaults: UserDefaults = .standard,
        finderIcon: FinderIconState = .live(),
        currentDockSession: @MainActor () -> String? = { DockSession.current() },
        updateFinder: @MainActor (Self) -> Bool = { $0.updateFinderIcon() },
        updateDock: @MainActor (Self) -> Void = { $0.showInDock() },
        notifyDockTile: @MainActor () -> Void = { postChangedNotification() }
    ) -> Bool {
        let selected = style ?? selected(in: defaults)
        let storedValue = defaults.string(forKey: defaultsKey)
        // A fresh install already has the primary icon. Only an explicit or saved
        // choice should replace an icon the user may have set outside BetterTile.
        // A Finder icon record also runs the step. Dark is often not saved, so after another copy
        // of the app picks Dark, only the record shows that this copy's icon may need a clear.
        let updatesFinder = style != nil || storedValue != nil
            || defaults.object(forKey: finderIconRecordKey) != nil
        let finderStep = updatesFinder
            ? updateFinderIfNeeded(selected, explicit: style != nil, defaults: defaults,
                                   finderIcon: finderIcon, updateFinder: updateFinder)
            : FinderStep(action: nil, succeeded: true)
        // Decide between the flat Dark picture and the Dock's own picture before the Dock tile
        // plug-in reads the saved choice.
        settleDockTile(selected: selected, explicit: style != nil, finderStep: finderStep,
                       defaults: defaults, finderIcon: finderIcon, currentDockSession: currentDockSession)
        // Clear the Finder override first so the Dock cannot pick up the old icon.
        updateDock(selected)
        // Notify the plug-in so it can refresh a pinned Dock tile that still shows a cached icon.
        notifyDockTile()
        return finderStep.succeeded
    }

    /// Applies the saved choice at launch. When the launch could not identify the Dock session, for
    /// example because BetterTile started before the Dock, it applies once more when a Dock runs.
    @MainActor
    static func applyAtLaunch(
        currentDockSession: @escaping @MainActor () -> String? = { DockSession.current() },
        apply: @escaping @MainActor (_ currentDockSession: @MainActor () -> String?) -> Void = {
            AppIconStyle.apply(currentDockSession: $0)
        },
        waitForDock: @MainActor (@escaping @MainActor () -> Void) -> Void = { DockAppearanceObserver.waitOnce($0) }
    ) {
        var sessionUnknown = false
        apply {
            let session = currentDockSession()
            if session == nil { sessionUnknown = true }
            return session
        }
        guard sessionUnknown else { return }
        // Once only: the retry does not wait again.
        waitForDock { apply(currentDockSession) }
    }

    // MARK: Waiting for a different Dock session

    /// Marks a saved Dark choice that must stay until the Dock restarts. The value is a Dock session
    /// identity (see `DockSession`) or `pendingDockSession`.
    ///
    /// The Dock caches the picture of a pinned tile for its whole session. After an alternate icon
    /// (Classic, Ice Blue, or a Finder icon) was shown, the Dock session may still hold that
    /// picture when the plug-in hands the tile back, and none of the five public calls tested
    /// refreshed it. So the saved `"dark"` stays, and the plug-in keeps drawing flat Dark, until the
    /// first apply in a different Dock session.
    static let darkWaitsForDockKey = "BetterTileDarkWaitsForDock"
    /// A picture of an icon other than Dark may be cached in a Dock session that BetterTile has not
    /// identified. This value never releases the saved Dark choice.
    static let pendingDockSession = "pending"

    /// The result of the Finder step. `action` is nil when the step did not run.
    struct FinderStep {
        var action: FinderIconAction?
        var succeeded: Bool
    }

    /// Sets the Dock-wait marker, writes `"dark"`, or removes both, after the Finder step.
    ///
    /// 1. Pending: an alternate is applied; or, only while a value is saved, Dark is applied and a
    ///    custom Finder icon remains on this bundle (including after a failed clear), or the record
    ///    names another path that still has a custom icon. Then the marker is `"pending"`, and rule 2
    ///    does not run.
    /// 2. Session: the Finder step cleared BetterTile's icon, or forgot this path's record with no
    ///    icon left; or the marker is `"pending"` and no icon remains; or a passive launch finds a
    ///    `"dark"` from an older version without a marker. Then the marker is the current Dock
    ///    session (`"pending"` when unknown in the first and last cases).
    /// 3. A clear (also a failed one), or a forget with no icon left, writes `"dark"` when no value is
    ///    saved. It never overwrites a saved value.
    ///
    /// Without a saved value and without rule 3, Dark does no file check and no Dock lookup: a
    /// user's own icon then stays the Dock's picture. The release removes `"dark"` and the marker
    /// only in a different Dock session than the one in the marker, or at once for an explicit Dark
    /// with no marker. The Dock identity is read only for rule 2 and the release, at most once.
    @MainActor
    private static func settleDockTile(
        selected: Self, explicit: Bool, finderStep: FinderStep, defaults: UserDefaults,
        finderIcon: FinderIconState, currentDockSession: @MainActor () -> String?
    ) {
        func setMarker(_ value: String) {
            // Write only a change: each write reaches the preferences daemon.
            guard defaults.string(forKey: darkWaitsForDockKey) != value else { return }
            defaults.set(value, forKey: darkWaitsForDockKey)
        }
        guard selected == defaultStyle else {
            // Rule 1: the Dock session now holds, or may soon hold, an alternate picture.
            setMarker(pendingDockSession)
            return
        }
        var storedValue = defaults.string(forKey: defaultsKey)
        let clearedOrForgot: Bool = switch finderStep.action {
        case .clear: true
        case .forget: !finderIcon.hasCustomIcon()
        default: false
        }
        // Rule 3.
        if clearedOrForgot, storedValue == nil {
            storedValue = defaultStyle.rawValue
            defaults.set(defaultStyle.rawValue, forKey: defaultsKey)
        }
        // Without a saved value, a user's own icon stays the Dock's picture.
        guard storedValue != nil else { return }
        // Rule 1, with precedence over rule 2.
        let failedClear = finderStep.action == .clear && !finderStep.succeeded
        if failedClear || finderIcon.hasCustomIcon()
            || anotherPathMayHaveACustomIcon(defaults: defaults, finderIcon: finderIcon) {
            setMarker(pendingDockSession)
            return
        }
        var sessionRead: String??
        func session() -> String? {
            if let sessionRead { return sessionRead }
            let value = currentDockSession()
            sessionRead = .some(value)
            return value
        }
        let marker = defaults.string(forKey: darkWaitsForDockKey)
        // Rule 2.
        if clearedOrForgot {
            setMarker(session() ?? pendingDockSession)
            return
        }
        if marker == pendingDockSession {
            if let current = session() { setMarker(current) }
            return
        }
        if marker == nil, !explicit, storedValue == defaultStyle.rawValue {
            // A `"dark"` from an older version: an alternate may still be cached in this session.
            setMarker(session() ?? pendingDockSession)
            return
        }
        // The release.
        guard storedValue == defaultStyle.rawValue, finderStep.succeeded else { return }
        if let marker {
            guard let current = session(), current != marker else { return }
        }
        // The Dock tile plug-in then hands the tile to the Dock, which draws Dark in the current
        // macOS icon style.
        defaults.removeObject(forKey: defaultsKey)
        defaults.removeObject(forKey: darkWaitsForDockKey)
    }

    /// True when the Finder icon record names another path that still has a custom icon, or whose
    /// icon BetterTile cannot look up: another copy of the app may still show its alternate. Only a
    /// confirmed absence, or a path that the check skips (in a privacy-protected location or
    /// through a symbolic link, see `FinderIconState.otherCopyIconPresence`), returns false. A file
    /// check only.
    @MainActor
    private static func anotherPathMayHaveACustomIcon(defaults: UserDefaults, finderIcon: FinderIconState) -> Bool {
        guard let record = FinderIconRecord(stored: defaults.object(forKey: finderIconRecordKey)),
              record.path != finderIcon.path
        else { return false }
        return finderIcon.customIconAtPath(record.path) != .absent
    }

    /// Shows this icon on the running app's Dock tile. Nil restores the system-rendered primary
    /// Icon Composer icon.
    @MainActor
    func showInDock() {
        NSApp.applicationIconImage = self == Self.defaultStyle ? nil : image
        NSApp.dockTile.display()
    }

    // MARK: Finder icon record

    /// Records the Finder icon that BetterTile wrote last: the style, the app build and path, and a
    /// digest of the icon data. The next launch skips the same write, and Dark or Reset removes
    /// only an icon that BetterTile wrote.
    static let finderIconRecordKey = "BetterTileFinderIconRecord"

    struct FinderIconRecord: Equatable {
        var style: String
        var build: String
        var path: String
        /// The digest of the icon data after the write. Nil when the data could not be read.
        var digest: String?

        init(style: String, build: String, path: String, digest: String?) {
            self.style = style
            self.build = build
            self.path = path
            self.digest = digest
        }

        init?(stored: Any?) {
            guard let values = stored as? [String: String],
                  let style = values["style"], let build = values["build"], let path = values["path"]
            else { return nil }
            self.init(style: style, build: build, path: path, digest: values["digest"])
        }

        var stored: [String: String] {
            var values = ["style": style, "build": build, "path": path]
            values["digest"] = digest
            return values
        }
    }

    /// The app bundle's custom Finder icon as BetterTile sees it.
    struct FinderIconState {
        var path: String
        var build: String
        /// Whether the bundle has a custom Finder icon (`Icon\r`). A file check only.
        var customIcon: @MainActor () -> CustomIconPresence
        /// Whether the bundle at another path has a custom Finder icon. A file check only.
        var customIconAtPath: @MainActor (String) -> CustomIconPresence
        /// A digest of the custom icon data, or nil without one. Reads about 0.5 MB.
        var digest: @MainActor () -> String?

        /// True unless the bundle has no custom Finder icon. An icon that BetterTile cannot look up
        /// counts as present. `finderIconAction` then keeps the record, so BetterTile forgets no
        /// record, writes no `"dark"`, and releases nothing.
        @MainActor
        func hasCustomIcon() -> Bool { customIcon() != .absent }

        /// `protectedLocations` are skipped by the check at another path: a skipped path counts
        /// as absent. Nil uses `ProtectedLocations.current()`, computed only when that check runs.
        static func live(bundle: Bundle = .main, protectedLocations: ProtectedLocations? = nil) -> Self {
            let path = bundle.bundleURL.path
            let iconPath = customIconPath(bundlePath: path)
            return Self(
                path: path,
                build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
                customIcon: { customIconPresence(atPath: iconPath) },
                customIconAtPath: { otherPath in
                    otherCopyIconPresence(bundlePath: otherPath,
                                          protectedLocations: protectedLocations ?? .current())
                },
                digest: {
                    // Finder keeps the icon in the resource fork of `Icon\r`.
                    guard let data = try? Data(contentsOf: URL(fileURLWithPath: iconPath + "/..namedfork/rsrc")),
                          !data.isEmpty
                    else { return nil }
                    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                }
            )
        }

        /// The check of another copy's custom icon at `bundlePath`. A file check in a protected
        /// location can raise a macOS Files and Folders prompt, which blocks the main thread until
        /// the user answers it. So a path in a protected location counts as absent, and so does a
        /// path that passes through a symbolic link, which can lead into such a location.
        static func otherCopyIconPresence(bundlePath: String, protectedLocations: ProtectedLocations) -> CustomIconPresence {
            guard !protectedLocations.contains(bundlePath) else { return .absent }
            if let result = symbolicLinkWalk(bundlePath) { return result }
            return customIconPresence(atPath: customIconPath(bundlePath: bundlePath))
        }

        /// Looks up each component of the absolute `path` from the root with `lstat`, which never
        /// follows a symbolic link. Nil when every component exists and none is a symbolic link.
        /// Otherwise the result for the other copy: absent for a symbolic link (skipped like a
        /// protected location) or a missing component, unknown when a component cannot be looked
        /// up.
        static func symbolicLinkWalk(_ path: String) -> CustomIconPresence? {
            var prefix = ""
            for component in path.split(separator: "/") {
                prefix += "/" + component
                var info = stat()
                guard lstat(prefix, &info) == 0 else {
                    switch errno {
                    case ENOENT, ENOTDIR: return .absent
                    default: return .unknown
                    }
                }
                if info.st_mode & S_IFMT == S_IFLNK { return .absent }
            }
            return nil
        }

        static func customIconPath(bundlePath: String) -> String {
            (bundlePath as NSString).appendingPathComponent("Icon\r")
        }

        /// Looks up `Icon\r` with `lstat`. `fileExists(atPath:)` returns false both for a missing
        /// file and for a path that BetterTile cannot inspect, such as a folder it may not read or
        /// an unavailable volume. Only "no such file" and "not a folder" count as absent.
        static func customIconPresence(atPath iconPath: String) -> CustomIconPresence {
            var info = stat()
            if lstat(iconPath, &info) == 0 { return .present }
            switch errno {
            case ENOENT, ENOTDIR: return .absent
            default: return .unknown
            }
        }
    }

    /// The result of a file check for a custom Finder icon.
    enum CustomIconPresence: Equatable {
        case present
        case absent
        /// The lookup failed for another reason than absence. BetterTile treats it like `present`.
        case unknown
    }

    /// Locations where a file check can raise a macOS privacy prompt, and other volumes. The check
    /// of another copy's recorded path does not look inside them.
    struct ProtectedLocations: Equatable {
        /// The user's home folder.
        var home: String
        /// The user's Desktop, Documents and Downloads folders.
        var userFolders: [String]
        /// The folder where macOS mounts volumes other than the boot volume: removable, network,
        /// and disk images.
        var volumesRoot = "/Volumes"

        /// The current user's folders, from `FileManager`. Computes paths only; touches no file.
        static func current(fileManager: FileManager = .default) -> Self {
            let folders: [FileManager.SearchPathDirectory] = [.desktopDirectory, .documentDirectory, .downloadsDirectory]
            return Self(home: fileManager.homeDirectoryForCurrentUser.path,
                        userFolders: folders.compactMap { fileManager.urls(for: $0, in: .userDomainMask).first?.path })
        }

        /// Every protected root: the user folders, iCloud Drive, File Provider storage (such as
        /// third-party cloud drives), and other volumes.
        var roots: [String] {
            userFolders + [
                (home as NSString).appendingPathComponent("Library/Mobile Documents"),
                (home as NSString).appendingPathComponent("Library/CloudStorage"),
                volumesRoot,
            ]
        }

        /// True when `path` is a root or lies inside one. Compares whole path components, ignoring
        /// case (the default macOS volume ignores case), so `~/DownloadsX` is not inside
        /// `~/Downloads`. A pure text comparison: it touches no file. A relative path counts as
        /// protected.
        func contains(_ path: String) -> Bool {
            guard let target = Self.components(path) else { return true }
            return roots.contains { root in
                guard let prefix = Self.components(root), prefix.count <= target.count else { return false }
                return zip(prefix, target).allSatisfy { $0 == $1 }
            }
        }

        /// The lowercased components of an absolute path, with `.` and `..` resolved as text and
        /// a leading `/System/Volumes/Data` removed: the data volume shows the same folders under
        /// that prefix. Nil for a relative path.
        private static func components(_ path: String) -> [String]? {
            guard path.hasPrefix("/") else { return nil }
            var result: [String] = []
            for component in path.split(separator: "/") {
                switch component {
                case ".": continue
                case "..": _ = result.popLast()
                default: result.append(component.lowercased())
                }
            }
            if result.starts(with: ["system", "volumes", "data"]) { result.removeFirst(3) }
            return result
        }
    }

    enum FinderIconAction: Equatable {
        /// Leave the Finder icon and the record as they are.
        case keep
        /// Leave the Finder icon as it is and forget the record: the icon is not BetterTile's.
        case forget
        /// Write the selected alternate icon.
        case write
        /// Remove the icon that BetterTile wrote.
        case clear
    }

    /// Decides the Finder icon write. `explicit` is a pick in Settings or Reset; otherwise this is a
    /// launch with a saved choice or with a Finder icon record. A launch with only a record applies
    /// Dark, the default.
    ///
    /// BetterTile changes an existing custom icon only when it can prove that it wrote that icon.
    /// Dark and Reset remove an icon whose digest matches the record, at any path: the data is
    /// BetterTile's own, also on a moved app. A launch with a saved alternate also needs the record
    /// to name this bundle path. An icon of unknown ownership (a record without a digest, an
    /// unreadable icon, an icon from before the record existed, another copy's record on a passive
    /// launch) stays.
    @MainActor
    static func finderIconAction(
        for selected: Self, explicit: Bool, record: FinderIconRecord?, finderIcon: FinderIconState
    ) -> FinderIconAction {
        if selected == defaultStyle {
            // Dark, Reset, or a launch with Dark saved or with only a record: remove only
            // BetterTile's own icon.
            guard let record else { return .keep }
            // A record of another path may belong to another copy of the app, which may still need
            // it. Only this path's record is forgotten.
            let notOurs: FinderIconAction = record.path == finderIcon.path ? .forget : .keep
            let presence = finderIcon.customIcon()
            // No icon left (for example after an update): nothing to remove.
            guard presence != .absent else { return notOurs }
            // An icon that cannot be looked up may still be BetterTile's. Keep both for a later try.
            guard presence == .present else { return .keep }
            // Without a digest the record cannot prove ownership.
            guard let recorded = record.digest else { return notOurs }
            // An icon that cannot be read now may still be BetterTile's. Keep both for a later try.
            guard let current = finderIcon.digest() else { return .keep }
            return current == recorded ? .clear : notOurs
        }
        if explicit { return .write }
        // A passive launch with a saved alternate. An update or a replacement bundle has no custom
        // icon, so the saved alternate goes back on.
        guard finderIcon.hasCustomIcon() else { return .write }
        guard let record, record.path == finderIcon.path else { return .keep }
        // The same build at the same place with an icon in place has nothing to write. A file check
        // only, so a repeated launch reads no icon data.
        if record.style == selected.rawValue, record.build == finderIcon.build { return .keep }
        // A different style or build: write only over an icon that BetterTile can prove it wrote.
        guard let recorded = record.digest, finderIcon.digest() == recorded else { return .keep }
        return .write
    }

    @MainActor
    private static func updateFinderIfNeeded(
        _ selected: Self, explicit: Bool, defaults: UserDefaults, finderIcon: FinderIconState,
        updateFinder: @MainActor (Self) -> Bool
    ) -> FinderStep {
        let record = FinderIconRecord(stored: defaults.object(forKey: finderIconRecordKey))
        let action = finderIconAction(for: selected, explicit: explicit, record: record, finderIcon: finderIcon)
        switch action {
        case .keep:
            return FinderStep(action: action, succeeded: true)
        case .forget:
            // Forget the record so that a later Dark or Reset never removes an icon that is not
            // BetterTile's.
            defaults.removeObject(forKey: finderIconRecordKey)
            return FinderStep(action: action, succeeded: true)
        case .write:
            guard updateFinder(selected) else { return FinderStep(action: action, succeeded: false) }
            let written = FinderIconRecord(style: selected.rawValue, build: finderIcon.build,
                                           path: finderIcon.path, digest: finderIcon.digest())
            defaults.set(written.stored, forKey: finderIconRecordKey)
            return FinderStep(action: action, succeeded: true)
        case .clear:
            // On failure keep the record, so the next launch tries again.
            guard updateFinder(selected) else { return FinderStep(action: action, succeeded: false) }
            // A record of another path stays: another copy of the app may still use it.
            if record?.path == finderIcon.path {
                defaults.removeObject(forKey: finderIconRecordKey)
            }
            return FinderStep(action: action, succeeded: true)
        }
    }

    /// Tells the Dock tile plug-in to read the stored choice again. The choice itself stays in user
    /// defaults; the notification carries no data.
    static func postChangedNotification(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        post: (Notification.Name) -> Void = {
            DistributedNotificationCenter.default().postNotificationName($0, object: nil, userInfo: nil, deliverImmediately: true)
        }
    ) {
        guard let bundleIdentifier else { return }
        // The plug-in runs in another process. Finish the defaults write before it reads.
        CFPreferencesAppSynchronize(bundleIdentifier as CFString)
        post(changedNotificationName(bundleIdentifier: bundleIdentifier))
    }

    @MainActor
    func updateFinderIcon(
        at bundleURL: URL = Bundle.main.bundleURL,
        loadImage: (String) -> NSImage? = { Bundle.main.image(forResource: $0) },
        setIcon: (NSImage?, String) -> Bool = { NSWorkspace.shared.setIcon($0, forFile: $1, options: []) }
    ) -> Bool {
        guard bundleURL.isFileURL, bundleURL.pathExtension == "app" else { return false }
        if self == Self.defaultStyle {
            return setIcon(nil, bundleURL.path)
        }
        // A missing alternate must not erase an existing Finder icon.
        guard let image = loadImage(resourceName) else { return false }
        return setIcon(image, bundleURL.path)
    }
}

enum WindowActionGroup: String, CaseIterable, Identifiable {
    case halves
    case thirds
    case quarters
    case sixths
    case positionAndSize
    case move
    case resize
    case displaysAndRestore
    case tabs

    var id: Self { self }

    var title: String {
        switch self {
        case .halves: "Halves"
        case .thirds: "Thirds"
        case .quarters: "Quarters"
        case .sixths: "Sixths"
        case .positionAndSize: "Position & Size"
        case .move: "Move"
        case .resize: "Resize"
        case .displaysAndRestore: "Displays & Restore"
        case .tabs: "Tabs"
        }
    }

    var actions: [WindowAction] {
        switch self {
        case .halves:
            [.leftHalf, .rightHalf, .topHalf, .bottomHalf]
        case .thirds:
            [.leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds]
        case .quarters:
            [.topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter]
        case .sixths:
            [
                .topLeftSixth, .topCenterSixth, .topRightSixth,
                .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth,
            ]
        case .positionAndSize:
            [.maximize, .almostMaximize, .center, .centerResize]
        case .move:
            [.moveLeft, .moveRight, .moveUp, .moveDown]
        case .resize:
            [.growWidth, .shrinkWidth, .growHeight, .shrinkHeight]
        case .displaysAndRestore:
            [.previousDisplay, .nextDisplay, .restore]
        case .tabs:
            [.showTabBar] + WindowAction.tabCommands
        }
    }

    static func assertComplete() {
#if DEBUG
        let grouped = flattenedActions
        assert(grouped.count == Set(grouped).count, "Window actions must appear in one UI group only.")
        assert(Set(grouped) == Set(WindowAction.allCases), "Every window action must appear in the UI.")
#endif
    }

    static var flattenedActions: [WindowAction] { allCases.flatMap(\.actions) }
}

enum MenuPanelMetrics {
    static let width: CGFloat = 332
    static let padding: CGFloat = 14
    static let scrollContentInset: CGFloat = 12
    static let tileHeight: CGFloat = 60
    static let gap: CGFloat = 7
    /// The header row height beside the BetterTile mark: the earlier symbol's 21.5 pt, rounded up so
    /// the 16 pt mark sits 3 pt from the top, on whole pixels at 1x and 2x.
    static let headerMarkRowHeight: CGFloat = 22
    static let tileWidth = (width - padding * 2 - gap) / 2
    /// The two tile columns and the gap between them.
    static let gridWidth = tileWidth * 2 + gap

    /// The document margins beside the tile grid in a scroll view whose clip view is `clipWidth` wide.
    /// With overlay scrollers the clip is the full 328 pt and each side keeps `scrollContentInset`, so
    /// the tiles line up with the panel's other content. A legacy scroller takes 13 pt from the clip;
    /// the leading margin then gives up the missing point and the trailing margin goes to zero, so
    /// both columns stay whole and nothing can scroll sideways.
    static func gutters(clipWidth: CGFloat) -> (leading: CGFloat, trailing: CGFloat) {
        let spare = max(0, clipWidth - gridWidth)
        let leading = min(scrollContentInset, spare)
        return (leading, spare - leading)
    }
    static let maximumActionHeight: CGFloat = 328
    static let columns = [
        GridItem(.fixed(tileWidth), spacing: gap),
        GridItem(.fixed(tileWidth), spacing: gap),
    ]

    static func actionHeight(actionCount: Int, editing: Bool = false) -> CGFloat {
        let rows = CGFloat((max(0, actionCount) + 1) / 2)
        return rows == 0 ? 72 : rows * tileHeight + max(0, rows - 1) * gap + (editing ? 22 + gap : 0)
    }

    static func viewportHeight(actionCount: Int, editing: Bool, availableHeight: CGFloat, chromeHeight: CGFloat) -> CGFloat {
        min(actionHeight(actionCount: actionCount, editing: editing), maximumActionHeight,
            max(0, availableHeight - chromeHeight))
    }

}

@main
enum BetterTileApplication {
    @MainActor
    static func main() {
        let application = NSApplication.shared
#if DEBUG
        if CommandLine.arguments.contains("--preview-workspaces") {
            let preview = WorkspacePreviewDelegate()
            application.delegate = preview
            withExtendedLifetime(preview) { application.run() }
            return
        }
        if CommandLine.arguments.contains("--preview-setup") {
            let preview = SetupPreviewDelegate()
            application.delegate = preview
            withExtendedLifetime(preview) { application.run() }
            return
        }
#endif
        let delegate = BetterTileAppDelegate()
        application.delegate = delegate
        application.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor
final class BetterTileAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private static let signposter = OSSignposter(
        subsystem: "com.lmckarma.BetterTile",
        category: "ApplicationUI"
    )

    private var launchedWorkspaces: WorkspaceRuntime?
    private lazy var model = BetterTileModel(
        store: .defaultStore(directoryName: BetterTileVariant.configurationDirectoryName),
        prepareWorkspaces: { [unowned self] in self.launchedWorkspaces = Self.makeWorkspaces(for: $0) }
    )
#if !DEBUG
    private lazy var updatePresentation = UpdatePresentationModel(
        runningBuildVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    )
    private lazy var updaterController = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: self,
        userDriverDelegate: self
    )
    private var mainUpdateMenuItem: NSMenuItem?
#endif
    private static func makeWorkspaces(for model: BetterTileModel) -> WorkspaceRuntime {
        let folder = model.savedLayoutActions.files.directory.deletingLastPathComponent()
        return WorkspaceRuntime(model: model, defaults: .standard, store: WorkspaceStore(url: folder.appendingPathComponent("Workspaces.json")))
    }

    private var workspaces: WorkspaceRuntime {
        let ready = model
        if let launchedWorkspaces { return launchedWorkspaces }
        // Tests may inject a previously constructed model.
        let runtime = Self.makeWorkspaces(for: ready)
        launchedWorkspaces = runtime
        return runtime
    }
    private var modelStarted = false
    private let menuPanelHolder = MenuPanelHolder<BetterTileMenuPanel>()
    private var menuPanel: MenuPanelController<BetterTileMenuPanel>? { menuPanelHolder.panel }
    private lazy var menuPanelDesktops = MenuPanelDesktops(model: model)
    private var statusItem: NSStatusItem!
    private var repairStatusItem: NSStatusItem!
    private var updateBadge: MenuBarUpdateBadgeView?
    private var renderedMenuBarIconStyle: MenuBarIconStyle?
    private var renderedMenuBarUpdateMark: MenuBarUpdateMark = .defaultMark
    private var menuBarIconStyleObserver: (any NSObjectProtocol)?
    private let settings = SettingsWindowHolder()
    private var settingsWindow: NSWindow? { settings.window }
    private let setupHolder = SetupWindowHolder()
    private var setupWindow: NSWindow? { setupHolder.window }
    private var globalDismissMonitor: Any?
    private var localDismissMonitor: Any?

#if BETTERTILE_TEST_HOOKS
    private var closeMenuPanelForTesting: ((MenuPanelCloseReason) -> Void)?

    convenience init(model: BetterTileModel, closeMenuPanel: @escaping (MenuPanelCloseReason) -> Void) {
        self.init()
        self.model = model
        closeMenuPanelForTesting = closeMenuPanel
    }
#endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !isRunningFromReadOnlyVolume else {
            showMoveToApplicationsAlertAndQuit()
            return
        }
        guard quitRunningSiblingIfNeeded() else { return }
        modelStarted = true
        model.openSettings = { [weak self] in self?.showSettings() }
        model.ownWindowFrames = { [weak self] in
            guard let self, let screen = NSScreen.screens.first else { return nil }
            return [settingsWindow, setupWindow].compactMap { window in
                guard let window, window.isVisible, !window.isMiniaturized, window.isOnActiveSpace else { return nil }
                return CoordinateConverter.toTopLeft(window.frame, mainScreenFrame: screen.frame)
            }
        }
        WindowActionGroup.assertComplete()
        ColorModePreference.apply()
        AppIconStyle.applyAtLaunch()
        installMainMenu()
        createStatusItems()
#if DEBUG
        renderStatusItem()
#else
        renderUpdateIndicator()
#endif
        observeMenuBarIconStyle()
        model.setMenuBarItemsVisible = { [weak self] in self?.setStatusItemsVisible($0) }
        setStatusItemsVisible(MenuBarItemVisibility(model.configuration))
#if !DEBUG
        // Start the release updater only after the status item exists: its
        // delegate callbacks drive the update-available indicator.
        _ = updaterController
#endif
#if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let page = diagnosticSetupPage(arguments: arguments) {
            DispatchQueue.main.async { [weak self] in self?.presentSetupAssistant(page: page) }
            return
        } else if arguments.contains("--diagnostic-open-setup") {
            DispatchQueue.main.async { [weak self] in self?.presentSetupAssistant(page: .welcome) }
            return
        } else if let cycles = diagnosticCycleCount(prefix: "--diagnostic-cycle-popover=", arguments: arguments) {
            DispatchQueue.main.async { [weak self] in self?.cyclePopover(remaining: cycles) }
            return
        } else if let cycles = diagnosticCycleCount(prefix: "--diagnostic-cycle-settings=", arguments: arguments) {
            DispatchQueue.main.async { [weak self] in self?.cycleSettings(remaining: cycles) }
            return
        } else if arguments.contains("--diagnostic-open-settings") {
            DispatchQueue.main.async { [weak self] in self?.showSettings() }
            return
        } else if arguments.contains("--diagnostic-open-popover") {
            DispatchQueue.main.async { [weak self] in self?.showPopover() }
            return
        }
#endif
        workspaces.resumePreferences()
        // Decide synchronously. The window is built on the next run-loop turn,
        // so a nil setupWindow here does not mean it is safe to open Mission Control.
        let page = setupPageAtLaunch
        if let page, page != .whatsNew {
            DispatchQueue.main.async { [weak self] in self?.presentSetupAssistant(page: page) }
        } else {
            let launch = NSAppleEventManager.shared().currentAppleEvent
            workspaces.reviewLaunch(launchedAtLogin: launch?.eventID == kAEOpenApplication &&
                launch?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem)
            if page == .whatsNew { Task { [weak self] in await self?.showWhatsNewOnce() } }
        }
    }

    private var setupPageAtLaunch: SetupPage? {
        SetupPage.atLaunch(completionVersion: model.configuration.setupCompletionVersion,
                           granted: model.hasAccessibilityPermission)
    }

    /// What’s New waits for a workspace restore or its offer to end.
    private func showWhatsNewOnce() async {
        while workspaces.launchPanel != nil || workspaces.setup.busy { try? await Task.sleep(for: .milliseconds(500)) }
        guard setupWindow == nil, setupPageAtLaunch == .whatsNew else { return }
        presentSetupAssistant(page: .whatsNew)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        showSettings()
        return true
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let settingsItem = NSMenuItem(
            title: "Open Settings…",
            action: #selector(showSettings),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)
        return menu
    }

    func applicationDidHide(_ notification: Notification) {
        if modelStarted { model.settingsForeground.clear() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if modelStarted { workspaces.finishBeforeQuit() }
        if modelStarted { model.shutdown() }
    }

    private var isRunningFromReadOnlyVolume: Bool {
        let values = try? Bundle.main.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        return ApplicationVolume.requiresRelocation(volumeIsReadOnly: values?.volumeIsReadOnly)
    }

    private func quitRunningSiblingIfNeeded() -> Bool {
        guard let sibling = NSRunningApplication.runningApplications(
            withBundleIdentifier: BetterTileVariant.siblingBundleIdentifier
        ).first(where: { !$0.isTerminated }) else { return true }

        var userChoseToQuitSibling: Bool?
        var terminationRequestAccepted: Bool?
        var deadline: Date?
        while true {
            let decision = SiblingApplicationLaunch.nextDecision(
                userChoseToQuitSibling: userChoseToQuitSibling,
                terminationRequestAccepted: terminationRequestAccepted,
                siblingIsTerminated: sibling.isTerminated,
                deadlinePassed: deadline.map { Date.now >= $0 } ?? false
            )
            switch decision {
            case .askUser:
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "\(BetterTileVariant.siblingDisplayName) Is Already Running"
                alert.informativeText = "Only one BetterTile variant can manage windows at a time."
                alert.alertStyle = .warning
                alert.addButton(withTitle: "Quit \(BetterTileVariant.siblingDisplayName) & Continue")
                alert.addButton(withTitle: "Quit \(BetterTileVariant.displayName)")
                userChoseToQuitSibling = alert.runModal() == .alertFirstButtonReturn
            case .requestTermination:
                terminationRequestAccepted = sibling.terminate()
                deadline = Date.now.addingTimeInterval(3)
            case .waitForTermination:
                let nextCheck = min(deadline ?? Date.now, Date.now.addingTimeInterval(0.05))
                RunLoop.current.run(mode: .default, before: nextCheck)
            case .continueLaunching:
                return true
            case .quitCurrentApplication:
                NSApp.terminate(nil)
                return false
            case .showTerminationFailure:
                showSiblingTerminationFailure()
                NSApp.terminate(nil)
                return false
            }
        }
    }

    private func showSiblingTerminationFailure() {
        NSApp.activate(ignoringOtherApps: true)
        let failure = NSAlert()
        failure.messageText = "Could Not Quit \(BetterTileVariant.siblingDisplayName)"
        failure.informativeText = "Quit it manually, then reopen \(BetterTileVariant.displayName)."
        failure.alertStyle = .warning
        failure.addButton(withTitle: "Quit \(BetterTileVariant.displayName)")
        failure.runModal()
    }

    private func showMoveToApplicationsAlertAndQuit() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Move BetterTile to Applications"
        alert.informativeText = "Drag BetterTile into the Applications folder before opening it so updates can be installed."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Open Applications")
        alert.addButton(withTitle: "Quit")
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
        }
        NSApp.terminate(nil)
    }

    /// Creates the menu bar item that opens the panel, then the Repair Layout item beside it.
    private func createStatusItems() {
        let main = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        main.autosaveName = "BetterTileMenuBarItem"
        main.behavior = []
        statusItem = main
        guard let mainButton = main.button else { return }
        let badge = MenuBarUpdateBadgeView(kind: .dot)
        badge.isHidden = true
        mainButton.addSubview(badge)
        updateBadge = badge
        mainButton.target = self
        mainButton.action = #selector(statusItemClicked)
        MenuPanelStatusButton.configure(mainButton)
        mainButton.toolTip = BetterTileVariant.displayName

        let repair = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        repair.autosaveName = "BetterTileRepairMenuBarItem"
        repairStatusItem = repair
        guard let repairButton = repair.button else { return }
        let repairImage = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "Repair Layout")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        repairImage?.isTemplate = true
        repairButton.image = repairImage
        repairButton.target = self
        repairButton.action = #selector(repairCurrentLayout)
        repairButton.toolTip = "Repair Layout"
    }

    /// The version of an update that is ready, or nil. Debug builds never show an update, except
    /// with `--diagnostic-menu-bar-update-dot`, which shows the selected update mark for a live check.
    private var availableUpdateVersion: String? {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--diagnostic-menu-bar-update-dot") ? "0.0.0" : nil
#else
        updatePresentation.state.availableUpdate?.displayVersion
#endif
    }

    /// Draws the status item from the chosen icon style, the update mark and the update state.
    private func renderStatusItem() {
        guard let button = statusItem?.button else { return }
        let presentation = MenuBarStatusPresentation(
            style: MenuBarIconStyle.selected(), mark: MenuBarUpdateMark.selected(), updateVersion: availableUpdateVersion
        )
        button.image = presentation.image()
        button.contentTintColor = nil
        button.toolTip = presentation.description
        button.setAccessibilityLabel(presentation.description)
        if let updateBadge {
            updateBadge.isHidden = presentation.badge == nil
            if let kind = presentation.badge {
                updateBadge.kind = kind
                button.layoutSubtreeIfNeeded()
                updateBadge.place(on: button)
            }
        }
        renderedMenuBarIconStyle = presentation.style
        renderedMenuBarUpdateMark = presentation.mark
    }

    /// Settings → Menu Bar writes the style and the update mark to user defaults. Redraw the status
    /// item at once.
    private func observeMenuBarIconStyle() {
        menuBarIconStyleObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      MenuBarIconStyle.selected() != self.renderedMenuBarIconStyle
                        || MenuBarUpdateMark.selected() != self.renderedMenuBarUpdateMark else { return }
                self.renderStatusItem()
            }
        }
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu()
        } else if let menuPanel, menuPanel.isShown {
            menuPanel.toggle(relativeTo: .zero, visibleFrame: .zero)
        } else {
            showPopover()
        }
    }

    /// Show menu bar icon off hides both status items. Settings stays reachable by reopening the app.
    /// Hiding only changes visibility, so AppKit keeps each item's saved position for its autosave name.
    private func setStatusItemsVisible(_ visibility: MenuBarItemVisibility) {
        if !visibility.main { closePopover() }
        statusItem?.isVisible = visibility.main
        repairStatusItem?.isVisible = visibility.repair
        if !visibility.main { menuPanelHolder.releaseIfClosed() }
    }

    private func showPopover() {
        let interval = Self.signposter.beginInterval("showPopover")
        defer { Self.signposter.endInterval("showPopover", interval) }
        guard let button = statusItem.button,
              let geometry = MenuPanelStatusButton.presentationGeometry(
                for: button, isVisible: statusItem.isVisible, window: button.window,
                visibleFrame: button.window?.screen?.visibleFrame) else { return }
        let panelHeight = max(0, geometry.visibleFrame.height - 24)
        menuPanelDesktops.willOpen()
#if DEBUG
        let panel = BetterTileMenuPanel(
            model: model,
            desktops: menuPanelDesktops,
            panelHeight: panelHeight,
            openSetup: { [weak self] in self?.showSetupAssistant() },
            openSettings: { [weak self] in self?.showSettings() },
            openHelp: { [weak self] in self?.showHelpMenu(below: $0) },
            quit: { NSApp.terminate(nil) },
            close: { [weak self] in self?.closePopover(reason: .command) },
            surfaceChanged: { [weak self] in self?.menuPanel?.glass.overlayAppearance = $0 }
        )
#else
        let panel = BetterTileMenuPanel(
            model: model,
            desktops: menuPanelDesktops,
            panelHeight: panelHeight,
            updatePresentation: updatePresentation,
            checkForUpdates: { [weak self] in self?.checkForUpdates(nil) },
            openSetup: { [weak self] in self?.showSetupAssistant() },
            openSettings: { [weak self] in self?.showSettings() },
            openHelp: { [weak self] in self?.showHelpMenu(below: $0) },
            quit: { NSApp.terminate(nil) },
            close: { [weak self] in self?.closePopover(reason: .command) },
            surfaceChanged: { [weak self] in self?.menuPanel?.glass.overlayAppearance = $0 }
        )
#endif
        let controller: MenuPanelController<BetterTileMenuPanel>
        if let existing = menuPanel {
            existing.update(rootView: panel, appearance: model.configuration.overlayAppearance)
            controller = existing
        } else {
            let creation = Self.signposter.beginInterval("createPopoverHost")
            let closeCallbacks = MenuPanelCloseCallbacks(model: model,
                closeReason: { [weak self] in self?.menuPanel?.closeReason },
                onDismiss: { [weak self, weak button] in
                    if let button { MenuPanelStatusButton.setPanelShown(false, on: button) }
                    self?.menuPanelDesktops.didClose()
                    self?.stopPanelDismissWatchers()
                })
            controller = MenuPanelController(rootView: panel, appearance: model.configuration.overlayAppearance,
                onShow: { [weak button] in
                    if let button { MenuPanelStatusButton.setPanelShown(true, on: button) }
                }, onShown: { [weak self] in self?.menuPanelDesktops.didOpen() }, onDismiss: closeCallbacks.onDismiss,
                onDidClose: { [weak self] _ in
                    self?.menuPanelHolder.didClose(canOpenAgain: self?.statusItem?.isVisible == true)
                })
            menuPanelHolder.panel = controller
            Self.signposter.endInterval("createPopoverHost", creation)
        }
        model.menuPanelIsShown = { [weak self] in self?.menuPanel?.isShown == true }
        model.menuPanelWillOpen()
        controller.show(relativeTo: geometry.anchor, visibleFrame: geometry.visibleFrame)
        NSApp.activate(ignoringOtherApps: true)
        startPanelDismissWatchers()
    }

    private func closePopover(reason: MenuPanelCloseReason = .programmatic) {
        let interval = Self.signposter.beginInterval("closePopover")
        defer { Self.signposter.endInterval("closePopover", interval) }
#if BETTERTILE_TEST_HOOKS
        if let closeMenuPanelForTesting { closeMenuPanelForTesting(reason); return }
#endif
        menuPanel?.dismiss(reason: reason)
        if let button = statusItem?.button { MenuPanelStatusButton.setPanelShown(false, on: button) }
        stopPanelDismissWatchers()
    }

    /// Watches clicks and keys that should close the menu panel while it is open.
    private func startPanelDismissWatchers() {
        stopPanelDismissWatchers()
        globalDismissMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.menuPanel?.routeGlobalMouseDown(event, isOverStatusItem: self.pointerIsOverStatusItem())
            }
        }
        localDismissMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            // NSEvent is not Sendable, so the routed event leaves the main-actor block through a local.
            var routed: NSEvent? = event
            MainActor.assumeIsolated {
                guard let self, let panel = self.menuPanel else { return }
                let excluded = MenuPanelDismissRules.comesFromExcludedWindow(
                    eventWindow: event.window,
                    isKeyDown: event.type == .keyDown,
                    keyWindow: NSApp.keyWindow,
                    excludedWindows: [self.settingsWindow, self.setupWindow].compactMap { $0 })
                let overStatusItem = event.type != .keyDown && self.pointerIsOverStatusItem()
                routed = panel.route(event, isExcludedWindow: excluded, isOverStatusItem: overStatusItem)
            }
            return routed
        }
    }

    private func stopPanelDismissWatchers() {
        if let globalDismissMonitor { NSEvent.removeMonitor(globalDismissMonitor) }
        if let localDismissMonitor { NSEvent.removeMonitor(localDismissMonitor) }
        globalDismissMonitor = nil
        localDismissMonitor = nil
    }

    private func pointerIsOverStatusItem() -> Bool {
        guard let button = statusItem?.button, let window = button.window else { return false }
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        return MenuPanelDismissRules.statusItemHitArea(around: frame).contains(NSEvent.mouseLocation)
    }

#if DEBUG
    private func diagnosticSetupPage(arguments: [String]) -> SetupPage? {
        let prefix = "--diagnostic-setup-page="
        return arguments
            .first(where: { $0.hasPrefix(prefix) })
            .flatMap { SetupPage(diagnosticName: String($0.dropFirst(prefix.count))) }
    }

    private func diagnosticCycleCount(prefix: String, arguments: [String]) -> Int? {
        arguments
            .first(where: { $0.hasPrefix(prefix) })
            .flatMap { Int($0.dropFirst(prefix.count)) }
            .map { max(0, $0) }
    }

    private func cyclePopover(remaining: Int) {
        guard remaining > 0 else { return }
        showPopover()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.closePopover()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                self?.cyclePopover(remaining: remaining - 1)
            }
        }
    }

    private func cycleSettings(remaining: Int) {
        guard remaining > 0 else { return }
        showSettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.settingsWindow?.performClose(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                self?.cycleSettings(remaining: remaining - 1)
            }
        }
    }
#endif

    /// The menu of a secondary click on the menu bar icon.
    func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        populateApplicationCommands(in: menu)
        // The same commands in the menu bar leave this choice to macOS.
        for item in menu.items { item.showIcon(item.image) }
        return menu
    }

    private func showContextMenu() {
        closePopover()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            statusItem.menu = makeContextMenu()
            statusItem.button?.performClick(nil)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                statusItem.menu = nil
                if let button = statusItem.button {
                    MenuPanelStatusButton.setPanelShown(menuPanel?.isShown == true, on: button)
                }
            }
        }
    }

    @objc private func showSettings() {
        let interval = Self.signposter.beginInterval("showSettings")
        defer { Self.signposter.endInterval("showSettings", interval) }
        closePopover(reason: .settings)
        settings.show { drafts in
            let creation = Self.signposter.beginInterval("createSettings")
            defer { Self.signposter.endInterval("createSettings", creation) }
            _ = workspaces // A diagnostic launch may go straight to Settings.
#if DEBUG
            let settingsView = SettingsView(
                model: model,
                openSetup: { [weak self] in self?.showSetupAssistant() },
                layoutEditor: drafts.layout,
                workspaceEditor: drafts.workspace
            )
#else
            let settingsView = SettingsView(
                model: model,
                updatePresentation: updatePresentation,
                automaticallyChecksForUpdates: Binding(
                    get: { [weak self] in
                        self?.updaterController.updater.automaticallyChecksForUpdates ?? false
                    },
                    set: { [weak self] value in
                        self?.updaterController.updater.automaticallyChecksForUpdates = value
                    }
                ),
                checkForUpdates: { [weak self] in self?.checkForUpdates(nil) },
                openSetup: { [weak self] in self?.showSetupAssistant() },
                layoutEditor: drafts.layout,
                workspaceEditor: drafts.workspace
            )
#endif
            let host = NSHostingController(rootView: settingsView)
            let window = SettingsWindowChrome.makeSettingsWindow(
                host: host, title: "\(BetterTileVariant.displayName) Settings")
            window.delegate = self
            return window
        }
    }

    @objc private func showSetupAssistant() {
        presentSetupAssistant(page: .welcome)
    }

    @objc private func showWhatsNew() {
        presentSetupAssistant(page: .whatsNew)
    }

    private func presentSetupAssistant(page: SetupPage) {
        model.settingsForeground.clear()
        closePopover(reason: .command)
        _ = workspaces // Diagnostic launches can go straight to Setup.
        let (window, created) = setupHolder.open(page, model: model, delegate: self)
        NSApp.activate(ignoringOtherApps: true)
        if created { window.center() }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func windowDidMove(_ notification: Notification) { model.ownWindowGeometryChanged() }
    func windowDidResize(_ notification: Notification) { model.ownWindowGeometryChanged() }
    func windowDidMiniaturize(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === settingsWindow { model.settingsForeground.clear() }
        model.ownWindowGeometryChanged()
    }

    func windowDidDeminiaturize(_ notification: Notification) { model.ownWindowGeometryChanged() }

    func windowDidBecomeKey(_ notification: Notification) {
        if let window = notification.object as? NSWindow {
            if window === settingsWindow {
                model.settingsForeground.track(window) { [weak self] in self?.model.settingsSpace(on: $0) }
            } else if window === setupWindow {
                model.settingsForeground.clear()
            }
        }
        model.ownWindowGeometryChanged()
    }

    func windowDidChangeScreen(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === settingsWindow, window.isKeyWindow {
            model.settingsForeground.selected()
        }
        model.ownWindowGeometryChanged()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === settingsWindow || window === setupWindow
        else { return }
        if window === settingsWindow { model.settingsForeground.clear() }
        let interval = Self.signposter.beginInterval("closeWindow")
        defer { Self.signposter.endInterval("closeWindow", interval) }
        if window === settingsWindow { settings.windowWillClose() }
        model.flushConfiguration()
        // Read visibility after AppKit has finished closing the window.
        Task { @MainActor [weak self] in self?.model.ownWindowGeometryChanged() }
        if window === setupWindow { setupHolder.windowWillClose() }
    }

    @objc private func showTabBar() {
        MenuPanelCommand.showTabBar.perform(model: model) { closePopover(reason: $0) }
    }

    @objc private func repairCurrentLayout() {
        MenuPanelCommand.repairLayout.perform(model: model) { closePopover(reason: $0) }
    }

    @objc private func quitApplication() {
        NSApp.terminate(nil)
    }

#if !DEBUG
    /// Sparkle skips its own activation when the app is already active, which it
    /// is whenever the popover opened it. Sparkle also skips the delegate callback
    /// when it brings an existing update back into focus, so close Settings for
    /// that active session here. A newly found update closes it in the callback.
    @objc private func checkForUpdates(_ sender: Any?) {
        closePopover(reason: .command)
        NSApp.activate(ignoringOtherApps: true)
        let updater = updaterController.updater
        if updatePresentation.state.availableUpdate != nil,
           updater.sessionInProgress,
           updater.canCheckForUpdates {
            settingsWindow?.close()
        }
        updaterController.checkForUpdates(sender)
    }
#endif

    /// The Help button of the menu panel. The panel stays open until the user chooses.
    private func showHelpMenu(below anchor: NSView) {
        model.commands.presentMenuBelow(makeHelpMenu(), anchor)
    }

    func makeHelpMenu() -> NSMenu {
        let menu = NSMenu()
        addItem("Setup Assistant…", symbol: "checklist", action: #selector(showSetupAssistant), to: menu)
        addItem("Troubleshooting", symbol: "lifepreserver", action: #selector(openTroubleshooting), to: menu)
        menu.addItem(.separator())
        addSupportItems(to: menu)
        for item in menu.items { item.showIcon(item.image) }
        return menu
    }

    @objc private func openTroubleshooting() {
        closePopover(reason: .command)
        openSupportPage(SupportLink.troubleshooting, titled: "Troubleshooting")
    }

    @objc private func sendFeedback() {
        closePopover(reason: .command)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        openSupportPage(FeedbackLink.url(version: version, build: build), titled: "the feedback form")
    }

    private func openSupportPage(_ url: URL?, titled page: String) {
        if let failure = SupportLink.open(url, titled: page, using: NSWorkspace.shared.open) {
            model.presentActionResult(succeeded: false, feedback: failure, displayID: nil)
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(copyDiagnostics) || CopyDiagnosticsCommand.isAvailable(in: model)
    }

    @objc private func copyDiagnostics() {
        closePopover(reason: .command)
#if DEBUG
        let automaticUpdateChecks: Bool? = nil
#else
        let automaticUpdateChecks: Bool? = updaterController.updater.automaticallyChecksForUpdates
#endif
        CopyDiagnosticsCommand.perform(model: model, automaticUpdateChecks: automaticUpdateChecks)
    }

#if !DEBUG
    /// Translates one updater outcome into the menu-bar indicator. The decision
    /// itself lives in `UpdateIndicator` so it can be tested without Sparkle.
    private func applyUpdateEvent(_ event: UpdateIndicatorEvent) {
        updatePresentation.apply(event)
        renderUpdateIndicator()
    }

    private func renderUpdateIndicator() {
        renderStatusItem()
        configureUpdateMenuItem(mainUpdateMenuItem)
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        immediateFocus
    }

    /// Sparkle calls this before it shows the update window, and again with
    /// `willShowUpdate` false for a gentle scheduled reminder that only marks
    /// the menu bar. Close Settings before presenting the update window to
    /// keep one window in front for the update decision. Leave Settings open
    /// when no update is found.
    func standardUserDriverWillHandleShowingUpdate(
        _ willShowUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state _: SPUUserUpdateState
    ) {
        if willShowUpdate { settingsWindow?.close() }
        applyUpdateEvent(.foundValidUpdate(AvailableUpdate(
            displayVersion: update.displayVersionString,
            buildVersion: update.versionString
        )))
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        applyUpdateEvent(.confirmedNoUpdate)
    }

    /// Sparkle reports a failed cycle here. A check that could not complete says
    /// nothing about whether an update exists, so the indicator is left alone.
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        if error != nil { applyUpdateEvent(.checkFailed) }
    }

    func updater(
        _ updater: SPUUpdater,
        userDidMake choice: SPUUserUpdateChoice,
        forUpdate item: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        switch choice {
        case .skip: applyUpdateEvent(.userSkippedUpdate)
        case .install: applyUpdateEvent(.userBeganInstallingUpdate)
        case .dismiss: applyUpdateEvent(.userDeferredUpdate)
        @unknown default: break
        }
    }
#endif

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: BetterTileVariant.displayName)
#if DEBUG
        populateApplicationCommands(in: appMenu)
#else
        mainUpdateMenuItem = populateApplicationCommands(in: appMenu)
#endif
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(
            NSMenuItem(
                title: "Minimize",
                action: #selector(NSWindow.performMiniaturize(_:)),
                keyEquivalent: "m"
            )
        )
        windowMenu.addItem(
            NSMenuItem(
                title: "Bring All to Front",
                action: #selector(NSApplication.arrangeInFront(_:)),
                keyEquivalent: ""
            )
        )
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    @discardableResult
    private func addItem(_ title: String, symbol: String, action: Selector, keyEquivalent: String = "", to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.target = self
        menu.addItem(item)
        return item
    }

    /// The ways to reach the maintainer, the same in every menu that has them.
    private func addSupportItems(to menu: NSMenu) {
        addItem("Send Feedback…", symbol: "exclamationmark.bubble", action: #selector(sendFeedback), to: menu)
        addItem(CopyDiagnosticsCommand.menuTitle, symbol: "doc.on.doc", action: #selector(copyDiagnostics), to: menu)
    }

    @discardableResult
    func populateApplicationCommands(in menu: NSMenu) -> NSMenuItem? {
        @discardableResult
        func addItem(_ title: String, symbol: String, action: Selector, keyEquivalent: String = "") -> NSMenuItem {
            self.addItem(title, symbol: symbol, action: action, keyEquivalent: keyEquivalent, to: menu)
        }

        addItem("Setup Assistant…", symbol: "checklist", action: #selector(showSetupAssistant))
        addItem("What’s New…", symbol: "sparkles", action: #selector(showWhatsNew))
        addItem(model.commands.menuTitle(.action(.openSettings)), symbol: AppCommand.action(.openSettings).symbolName, action: #selector(showSettings), keyEquivalent: ",")
        addItem(model.commands.menuTitle(.window(.showTabBar)), symbol: AppCommand.window(.showTabBar).symbolName, action: #selector(showTabBar))
        let workspaceItem = NSMenuItem(title: "Desktop Workspaces", action: nil, keyEquivalent: "")
        workspaceItem.image = AppCommand.action(.desktopsMenu).menuImage()
        workspaceItem.submenu = workspaces.makeMenu()
        menu.addItem(workspaceItem)
        var updateItem: NSMenuItem?
#if !DEBUG
        updateItem = addItem("Check for Updates…", symbol: Self.updateSymbol, action: #selector(checkForUpdates(_:)))
        configureUpdateMenuItem(updateItem)
#endif
        addSupportItems(to: menu)
        menu.addItem(.separator())
        addItem("Quit \(BetterTileVariant.displayName)", symbol: MenuPanelRow.quit.symbolName, action: #selector(quitApplication), keyEquivalent: "q")
        return updateItem
    }

#if !DEBUG
    private static let updateSymbol = "arrow.down.circle"

    private func configureUpdateMenuItem(_ item: NSMenuItem?) {
        guard let item else { return }
        guard let update = updatePresentation.state.availableUpdate else {
            item.title = "Check for Updates…"
            item.image = NSImage(systemSymbolName: Self.updateSymbol, accessibilityDescription: nil)
            item.badge = nil
            item.toolTip = nil
            item.setAccessibilityLabel(nil)
            return
        }

        let description = "Update available, version \(update.displayVersion)"
        item.title = "Update Available…"
        item.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: description)
        item.badge = NSMenuItemBadge(string: update.displayVersion)
        item.toolTip = description
        item.setAccessibilityLabel(description)
    }
#endif
}

#if !DEBUG
extension BetterTileAppDelegate: SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {}
#endif

/// Open a support page only when the user chooses it. A failed handoff needs a browser-specific result.
enum SupportLink {
    static func open(_ url: URL?, titled page: String, using open: (URL) -> Bool) -> ResultPillFeedback? {
        if let url, open(url) { return nil }
        return .failure(title: "Couldn’t open \(page)", detail: "Check your default browser and try again.")
    }

    static let disclosures = URL(string: "https://github.com/LMC-Karma/BetterTile/blob/main/docs/SECURITY_DISCLOSURES.md")!
    static let troubleshooting = URL(string: "https://github.com/LMC-Karma/BetterTile#troubleshooting")!
}

/// The two colours shared by the menu panel's raised surfaces: the controls card, the action
/// tiles, the Settings, Help and Quit buttons, and the Snap Zones selector buttons.
enum MenuChromePalette {
    /// Light uses a fixed translucent white; Dark uses the system's fourth fill level. That fill would
    /// lighten Dark glass behind white text, so there the surface is a darker well.
    static func raisedSurface(for scheme: ColorScheme, onDarkGlass: Bool = false) -> AnyShapeStyle {
        switch scheme {
        case .dark: onDarkGlass ? AnyShapeStyle(Color.black.opacity(0.12)) : AnyShapeStyle(.fill.quaternary)
        default: AnyShapeStyle(Color.white.opacity(0.52))
        }
    }

    /// A hairline that darkens a light surface or lightens a dark one, stronger with Increase Contrast.
    static func cardBorder(for scheme: ColorScheme, increasedContrast: Bool) -> Color {
        let ink: Color = scheme == .dark ? .white : .black
        return ink.opacity(increasedContrast ? 0.24 : 0.11)
    }
}

/// The hover and press feedback shared by the menu tiles and the Snap Zones selector buttons.
enum ChromeButtonFeedback {
    static func tint(pressed: Bool, hovered: Bool) -> Color {
        if pressed { return Color.accentColor.opacity(0.2) }
        if hovered { return Color.accentColor.opacity(0.08) }
        return .clear
    }

    static func hoverAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.18)
    }

    static func pressAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.12)
    }
}

private struct BetterTileMenuPanel: View {
    @Bindable var model: BetterTileModel
    let desktops: MenuPanelDesktops
    let panelHeight: CGFloat
#if !DEBUG
    @Bindable var updatePresentation: UpdatePresentationModel
    let checkForUpdates: () -> Void
#endif
    let openSetup: () -> Void
    let openSettings: () -> Void
    let openHelp: (NSView) -> Void
    let quit: () -> Void
    let close: () -> Void
    let surfaceChanged: (OverlayAppearance) -> Void

    var body: some View {
        MenuPanelContent(
            model: model,
            desktops: desktops,
            availableHeight: panelHeight,
            openSetup: openSetup,
            openSettings: openSettings,
            openHelp: openHelp,
            quit: quit,
            close: close
        ) {
            MenuPanelCommandGrid(model: model, desktops: desktops, close: close)
        } notice: {
#if !DEBUG
            if let update = updatePresentation.state.availableUpdate {
                Button(action: checkForUpdates) {
                    HStack {
                        Label("Update available", row: .update).labelStyle(.menuPanel)
                        Spacer()
                        Text(update.displayVersion)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.fill.quaternary, in: Capsule())
                            .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.5))
                            .lineLimit(1)
                            .accessibilityLabel("Update available, version \(update.displayVersion)")
                    }
                    .padding(.horizontal, MenuPanelLabelStyle.inset)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View update, version \(update.displayVersion)")
            }
#endif
        }
        .onChange(of: model.configuration.overlayAppearance) { _, appearance in
            surfaceChanged(appearance)
        }
    }
}

/// The real menu and its editor share all presentation. Only the action grid
/// and callbacks differ: editing a preview cannot operate on the desktop.
struct MenuPanelContent<Actions: View, Notice: View>: View {
    @Bindable var model: BetterTileModel
    var isEditing = false
    /// Nil in the editor, which shows a sample instead of a live desktop.
    var desktops: MenuPanelDesktops?
    var availableHeight: CGFloat = 760
    var openSetup: (() -> Void)?
    var openSettings: (() -> Void)?
    /// Receives the Help button, so the menu opens below it.
    var openHelp: ((NSView) -> Void)?
    var quit: (() -> Void)?
    var close: (() -> Void)?
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let notice: () -> Notice
    @State private var chromeHeight: CGFloat = 286

    private var actionHeight: CGFloat {
        MenuPanelMetrics.viewportHeight(actionCount: model.panelCommands.count, editing: isEditing,
                                        availableHeight: availableHeight, chromeHeight: chromeHeight)
    }

    private var controls: some View {
            MenuPanelControls(
                hasAccessibilityPermission: isEditing || model.hasAccessibilityPermission,
                activeMode: model.activeLayoutMode,
                contextDescription: model.activeContextDescription,
                snappingEnabled: model.configuration.snappingEnabled,
                setMode: isEditing ? nil : { model.setActiveMode($0) },
                setSnappingEnabled: isEditing ? nil : { value in
                    model.updateConfiguration { $0.snappingEnabled = value }
                },
                repairLayout: isEditing ? nil : { close?(); model.repairCurrentLayout() },
                openSetup: openSetup
            )
    }

    var body: some View {
        let commands = model.panelCommands
        let hasOnlyWindowActions = commands.allSatisfy { if case .window = $0 { true } else { false } }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                // The row keeps about the height of the earlier 20 pt symbol, so the panel below barely moves.
                BrandPaneMark()
                    .frame(height: MenuPanelMetrics.headerMarkRowHeight)
                Text("BetterTile").font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(model.activeLayoutMode.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(PopupGlass.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .overlay(Capsule().strokeBorder(.separator))
            }

            notice()

            controls

            // Unused rows must not leave the space of a section.
            if isEditing || desktops != nil, isEditing || desktops?.keepsSpace == true
                || model.configuration.layoutWheel.isEnabled && model.commandSettings.settings.presets.count > 1 {
                VStack(spacing: MenuPanelMetrics.gap) { MenuPanelRows(model: model, desktops: desktops, close: { close?() }) }
            }

            if !isEditing { SavedLayoutPanelSection(model: model, openSettings: openSettings) }

            HStack {
                Label(hasOnlyWindowActions ? "Window actions" : "Actions", row: hasOnlyWindowActions ? .windowActions : .actions)
                    .labelStyle(.menuPanel)
                Spacer()
                Text("\(commands.count) selected")
            }
            .font(.system(size: 11))
            .padding(.horizontal, MenuPanelLabelStyle.inset)
            .foregroundStyle(PopupGlass.secondaryText)

            Group {
                if isEditing && !commands.isEmpty {
                    actions()
                } else {
                    MenuPanelScrollView {
                        if commands.isEmpty {
                            VStack(spacing: 6) {
                                Text("No window actions").fontWeight(.medium)
                                Text(isEditing ? "Choose actions on the left." : "Add actions in Menu Bar Settings.")
                                    .foregroundStyle(PopupGlass.secondaryText)
                            }
                            .font(.system(size: 12))
                            .frame(maxWidth: .infinity, minHeight: 72)
                        } else {
                            actions()
                        }
                    }
                }
            }
            .frame(height: actionHeight)
            .padding(.horizontal, -MenuPanelMetrics.scrollContentInset)

            Group {
                if !isEditing, let feedback = model.lastActionFeedback {
                    MenuPanelResult(message: feedback.message, mark: feedback.symbolName)
                } else {
                    Text(isEditing ? "Drag \(hasOnlyWindowActions ? "window actions" : "actions") into your preferred order."
                        : hasOnlyWindowActions ? "Choose an action for the focused window." : "Window actions use the focused window.")
                        .foregroundStyle(PopupGlass.secondaryText)
                        // On the line of the names, where a result has its text.
                        .padding(.leading, MenuPanelLabelStyle.textInset - MenuPanelLabelStyle.inset)
                }
            }
            .font(.system(size: 11))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, MenuPanelLabelStyle.inset)

            Divider()
            MenuPanelBottomBar(openSettings: openSettings, openHelp: openHelp, quit: quit)
        }
        .foregroundStyle(PopupGlass.secondaryText)
        .padding(MenuPanelMetrics.padding)
        .popupInk(model.configuration.overlayAppearance)
        .frame(width: MenuPanelMetrics.width)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { if !isEditing { model.savedLayoutActions.checkForChanges(); model.refreshSavedLayoutActionTarget() } }
        .onGeometryChange(for: CGFloat.self) { [actionHeight] proxy in
            proxy.size.height - actionHeight
        } action: { height in
            if abs(chromeHeight - height) > 0.5 { chromeHeight = height }
        }
    }
}

/// The geometry and window rules the menu panel's dismiss monitors apply to each event.
enum MenuPanelDismissRules {
    /// The status button's screen frame, widened 4 pt each side and heightened 8 pt above and
    /// below, so a click just beside the icon still counts as a click on it.
    static func statusItemHitArea(around buttonFrame: NSRect) -> NSRect {
        buttonFrame.insetBy(dx: -4, dy: -8)
    }

    /// True when the event belongs to Settings or Setup, which keep the panel open. A key press
    /// also counts when one of those windows is key.
    static func comesFromExcludedWindow(
        eventWindow: NSWindow?, isKeyDown: Bool, keyWindow: NSWindow?, excludedWindows: [NSWindow]
    ) -> Bool {
        func isExcluded(_ window: NSWindow?) -> Bool {
            guard let window else { return false }
            return excludedWindows.contains { $0 === window }
        }
        return isExcluded(eventWindow) || (isKeyDown && isExcluded(keyWindow))
    }
}

/// Use the native button's persistent on/off state without drawing menu-bar chrome.
@MainActor enum MenuPanelStatusButton {
    static func configure(_ button: NSStatusBarButton) {
        button.setButtonType(.pushOnPushOff)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.state = .off
    }

    static func presentationGeometry(for button: NSStatusBarButton, isVisible: Bool,
                                     window: NSWindow?, visibleFrame: NSRect?) -> (anchor: NSRect, visibleFrame: NSRect)? {
        // The push-on/push-off button toggles before its action, even when opening cannot proceed.
        setPanelShown(false, on: button)
        guard isVisible, let window, let visibleFrame else { return nil }
        return (window.convertToScreen(button.convert(button.bounds, to: nil)), visibleFrame)
    }

    static func setPanelShown(_ shown: Bool, on button: NSStatusBarButton) {
        button.state = shown ? .on : .off
        if !shown { button.isHighlighted = false }
    }
}

enum MenuPanelPhase { case hidden, opening, shown, closing }
/// Commands that close the menu panel before dispatching their action.
enum MenuPanelCommand: CaseIterable {
    case showTabBar, repairLayout

    @MainActor func perform(model: BetterTileModel, close: (MenuPanelCloseReason) -> Void) {
        close(.command)
        switch self {
        case .showTabBar: model.perform(.showTabBar, halo: .command)
        case .repairLayout: model.repairCurrentLayout()
        }
    }
}

/// The production close callbacks, shared with fake-system panel lifecycle tests.
@MainActor struct MenuPanelCloseCallbacks {
    let onDismiss: () -> Void

    init(model: BetterTileModel, closeReason: @escaping () -> MenuPanelCloseReason?,
         applicationIsActive: @escaping () -> Bool = { NSApp.isActive },
         onDismiss: @escaping () -> Void = {}) {
        self.init(closeReason: closeReason, applicationIsActive: applicationIsActive, onDismiss: onDismiss,
            didDismiss: { [weak model] in model?.menuPanelDidDismiss(authorization: $0) })
    }

    /// `didDismiss` receives the dismissal's focus rule. The model applies it at once, and again when a
    /// placement that commits after the dismissal ends its wait, with the application activity then.
    init(closeReason: @escaping () -> MenuPanelCloseReason?, applicationIsActive: @escaping () -> Bool,
         onDismiss: @escaping () -> Void = {}, didDismiss: @escaping (@escaping () -> Bool) -> Void) {
        self.onDismiss = {
            onDismiss()
            let reason = closeReason()
            didDismiss { reason?.allowsDeferredFocus(applicationIsActive: applicationIsActive()) == true }
        }
    }
}

enum MenuPanelCloseReason: CaseIterable {
    case statusItem, outsideClick, escape, command, settings, programmatic

    var restoresDeferredFocus: Bool {
        self == .statusItem || self == .escape
    }

    func allowsDeferredFocus(applicationIsActive: Bool) -> Bool {
        applicationIsActive && restoresDeferredFocus
    }
}

struct MenuPanelAnimation {
    let opening: Bool
    let reduceMotion: Bool
    var duration: TimeInterval { reduceMotion ? 0.12 : opening ? 0.26 : 0.18 }
    var hiddenScale: CGFloat { reduceMotion ? 1 : 0.25 }

    static func transform(scale: CGFloat, pivot: NSPoint, origin: NSPoint) -> CATransform3D {
        CATransform3DMakeAffineTransform(CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
            tx: (pivot.x - origin.x) * (1 - scale), ty: (pivot.y - origin.y) * (1 - scale)))
    }
}

/// Keeps the closed menu panel for a quick second look, then lets it go.
@MainActor final class MenuPanelHolder<Content: View> {
    var panel: MenuPanelController<Content>?
    private let idle: IdleRelease

    init(idle: IdleRelease = IdleRelease()) { self.idle = idle }

    /// Without its menu bar icon the panel cannot open again, so it goes at once.
    func didClose(canOpenAgain: Bool) {
        if canOpenAgain { idle.start { [weak self] in self?.releaseIfClosed() } } else { releaseIfClosed() }
    }

    /// Does nothing while the panel is open or its closing animation runs.
    func releaseIfClosed() {
        guard panel?.phase == .hidden else { return }
        idle.cancel()
        panel = nil
    }
}

/// A single popup material, without NSPopover's additional system backing or arrow.
@MainActor final class MenuPanelController<Content: View> {
    let panel = MenuPanelWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    let glass: PopupGlassHost
    var animationLayer: CALayer? { host.view.layer }
    private let host: MenuPanelHostingController<Content>
    private let presentWindow: (NSPanel) -> Void
    private let onShow: () -> Void
    private let onShown: () -> Void
    private let onDismiss: () -> Void
    private let onDidClose: (MenuPanelCloseReason) -> Void
    private weak var responderBeforeClosing: NSResponder?
    private var anchor = NSRect.zero
    private var visibleFrame = NSRect.zero
    private var presentationGeneration = 0
    private(set) var phase = MenuPanelPhase.hidden
    private(set) var closeReason: MenuPanelCloseReason?
    var isShown: Bool { phase == .opening || phase == .shown }
    private let reduceMotion: () -> Bool
    private let animate: ((MenuPanelAnimation, @escaping @MainActor () -> Void) -> Void)?

    init(rootView: Content, appearance: OverlayAppearance,
         presentWindow: @escaping (NSPanel) -> Void = { $0.makeKeyAndOrderFront(nil) },
         onShow: @escaping () -> Void = {},
         onShown: @escaping () -> Void = {},
         onDismiss: @escaping () -> Void = {},
         onDidClose: @escaping (MenuPanelCloseReason) -> Void = { _ in },
         reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
         animate: ((MenuPanelAnimation, @escaping @MainActor () -> Void) -> Void)? = nil) {
        self.reduceMotion = reduceMotion
        self.animate = animate
        host = MenuPanelHostingController(rootView: rootView)
        host.view.wantsLayer = true
        glass = PopupGlassHost(content: host.view, appearance: appearance)
        self.presentWindow = presentWindow
        self.onShow = onShow
        self.onShown = onShown
        self.onDismiss = onDismiss
        self.onDidClose = onDidClose
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Keep the glass stationary while the window fades and its controls grow from the status item.
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.level = .popUpMenu
        panel.contentView = glass
        panel.onCancel = { [weak self] in self?.dismiss(reason: .escape) }
        host.onSizeChange = { [weak self] in self?.position() }
        host.sizingOptions = .preferredContentSize
    }

    func update(rootView: Content, appearance: OverlayAppearance) {
        host.rootView = rootView
        glass.overlayAppearance = appearance
        if isShown { position() }
    }

    func show(relativeTo anchor: NSRect, visibleFrame: NSRect) {
        self.anchor = anchor
        self.visibleFrame = visibleFrame
        // The menu bar window can retain the system appearance when the app overrides it.
        // Resolve glass, plate and hosted labels in the app appearance, like other popups.
        panel.appearance = NSApp.appearance
        host.view.appearance = NSApp.appearance
        let wasHidden = phase == .hidden
        phase = .opening
        closeReason = nil
        presentationGeneration += 1
        let generation = presentationGeneration
        panel.ignoresMouseEvents = false
        panel.acceptsControlInput = true
        position()
        let transition = MenuPanelAnimation(opening: true, reduceMotion: reduceMotion())
        if wasHidden, let layer = animationLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panel.alphaValue = 0
            layer.opacity = 1
            layer.transform = hiddenTransform(for: transition)
            CATransaction.commit()
        }
        presentWindow(panel)
        if let responderBeforeClosing { panel.makeFirstResponder(responderBeforeClosing) }
        guard isShown, presentationGeneration == generation else { return }
        onShow()
        transitionAnimation(transition) { [weak self] in
            guard let self, self.presentationGeneration == generation, self.phase == .opening else { return }
            self.phase = .shown
            self.onShown()
        }
        // The status button's mouse-up tracking can clear its highlight after the action.
        // Reapply only for this opening; a queued callback must not revive a closed panel.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isShown, self.presentationGeneration == generation else { return }
            self.onShow()
        }
    }

    func toggle(relativeTo anchor: NSRect, visibleFrame: NSRect) {
        if isShown { dismiss(reason: .statusItem) } else { show(relativeTo: anchor, visibleFrame: visibleFrame) }
    }

    func dismiss(reason: MenuPanelCloseReason = .programmatic) {
        guard isShown else { return }
        phase = .closing
        closeReason = reason
        presentationGeneration += 1
        let generation = presentationGeneration
        panel.ignoresMouseEvents = true
        responderBeforeClosing = panel.firstResponder
        panel.makeFirstResponder(nil)
        panel.acceptsControlInput = false
        onDismiss()
        guard phase == .closing, presentationGeneration == generation else { return }
        transitionAnimation(MenuPanelAnimation(opening: false, reduceMotion: reduceMotion())) { [weak self] in
            guard let self, self.presentationGeneration == generation, self.phase == .closing else { return }
            self.panel.orderOut(nil)
            self.phase = .hidden
            self.responderBeforeClosing = nil
            self.onDidClose(reason)
        }
    }

    private func hiddenTransform(for transition: MenuPanelAnimation) -> CATransform3D {
        guard !transition.reduceMotion, let layer = animationLayer else { return CATransform3DIdentity }
        let glassPivot = NSPoint(x: min(glass.bounds.maxX, max(glass.bounds.minX, anchor.midX - panel.frame.minX)),
                                 y: glass.bounds.maxY)
        let pivot = host.view.convert(glassPivot, from: glass)
        let origin = NSPoint(x: layer.bounds.minX + layer.anchorPoint.x * layer.bounds.width,
                             y: layer.bounds.minY + layer.anchorPoint.y * layer.bounds.height)
        return MenuPanelAnimation.transform(scale: transition.hiddenScale, pivot: pivot, origin: origin)
    }

    private func transitionAnimation(_ transition: MenuPanelAnimation, completion: @escaping @MainActor () -> Void) {
        if let animate { animate(transition, completion); return }
        guard let layer = animationLayer else { completion(); return }
        let current = layer.presentation() ?? layer
        let transform = CABasicAnimation(keyPath: "transform")
        transform.fromValue = NSValue(caTransform3D: current.transform)
        transform.toValue = NSValue(caTransform3D: transition.opening ? CATransform3DIdentity : hiddenTransform(for: transition))
        let group = CAAnimationGroup()
        group.animations = transition.reduceMotion ? [] : [transform]
        group.duration = transition.duration
        group.timingFunction = transition.opening
            ? CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            : CAMediaTimingFunction(name: .easeIn)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: "menuPanelTransition")
        layer.opacity = 1
        layer.transform = transition.opening ? CATransform3DIdentity : hiddenTransform(for: transition)
        if !transition.reduceMotion { layer.add(group, forKey: "menuPanelTransition") }
        CATransaction.commit()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = transition.duration
            context.timingFunction = group.timingFunction
            panel.animator().alphaValue = transition.opening ? 1 : 0
        } completionHandler: {
            Task { @MainActor in completion() }
        }
    }

    func route(_ event: NSEvent, isExcludedWindow: Bool = false, isOverStatusItem: Bool = false) -> NSEvent? {
        guard isShown else { return event }
        if event.type == .keyDown {
            if event.keyCode == 53 {
                if isExcludedWindow { return event }
                dismiss(reason: .escape)
                return nil
            }
            return event
        }
        if event.window !== panel && !isExcludedWindow && !isOverStatusItem { dismiss(reason: .outsideClick) }
        return event
    }

    func routeGlobalMouseDown(_ event: NSEvent, isOverStatusItem: Bool) {
        _ = route(event, isOverStatusItem: isOverStatusItem)
    }

    private func position() {
        guard isShown, !visibleFrame.isEmpty else { return }
        let height = min(host.view.fittingSize.height, max(0, visibleFrame.height - 16))
        let frame = Self.frame(height: height, anchor: anchor, visibleFrame: visibleFrame)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
    }

    static func frame(height: CGFloat, anchor: NSRect, visibleFrame: NSRect) -> NSRect {
        let width = MenuPanelMetrics.width
        let x = max(visibleFrame.minX + 8, min(anchor.midX - width / 2, visibleFrame.maxX - 8 - width))
        let top = min(anchor.minY - 4, visibleFrame.maxY - 4)
        let y = max(visibleFrame.minY + 8, top - height)
        return NSRect(x: x, y: y, width: width, height: height)
    }
}

@MainActor final class MenuPanelWindow: NSPanel {
    var onCancel: (() -> Void)?
    var acceptsControlInput = true
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !acceptsControlInput { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func sendEvent(_ event: NSEvent) {
        if !acceptsControlInput, event.type == .keyDown || event.type == .keyUp { return }
        super.sendEvent(event)
    }
}

@MainActor private final class MenuPanelHostingController<Content: View>: NSHostingController<Content> {
    var onSizeChange: (() -> Void)?
    override var preferredContentSize: NSSize {
        didSet { if preferredContentSize != oldValue { onSizeChange?() } }
    }
}

/// Draw only the menu's dense mode track. Saved Layouts retains the native picker.
struct MenuPanelModePicker: NSViewRepresentable {
    @Binding var selection: LayoutMode
    var isInteractive = true

    func makeNSView(context: Context) -> MenuPanelModeControl {
        let control = MenuPanelModeControl(selection: selection)
        updateNSView(control, context: context)
        return control
    }

    func updateNSView(_ control: MenuPanelModeControl, context: Context) {
        control.isInteractive = isInteractive
        control.setSelection(selection)
        control.onSelect = { [weak control] mode in
            selection = mode
            // Read back even when the model refuses the request and SwiftUI has no update to send.
            control?.setSelection(selection)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MenuPanelModeControl, context: Context) -> CGSize? {
        NSSize(width: MenuPanelModeControl.width, height: MenuPanelModeControl.height)
    }
}

private struct MenuPanelModeTrack: View {
    var body: some View {
        RoundedRectangle(cornerRadius: PopupGlass.controlRadius, style: .continuous)
            .fill(.fill.quaternary)
            .allowsHitTesting(false)
    }
}

/// One material-free track, with native buttons for focus and activation.
@MainActor final class MenuPanelModeControl: NSView {
    static let width: CGFloat = 284
    static let height: CGFloat = 24
    private let track = NSHostingView(rootView: MenuPanelModeTrack())
    private(set) var buttons: [MenuPanelModeButton] = []
    private(set) var selection: LayoutMode = .manual
    private var focusedMode: LayoutMode?
    var isInteractive = true
    var onSelect: ((LayoutMode) -> Void)?
    var fullKeyboardAccess: () -> Bool = { NSApp.isFullKeyboardAccessEnabled }

    init(selection: LayoutMode) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.height))
        addSubview(track)
        for mode in LayoutMode.availableModes {
            let button = MenuPanelModeButton(mode: mode)
            button.owner = self
            button.target = self
            button.action = #selector(choose(_:))
            buttons.append(button)
            addSubview(button)
        }
        setSelection(selection)
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.width, height: Self.height) }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        track.frame = bounds
        let width = bounds.width / CGFloat(buttons.count)
        for (i, button) in buttons.enumerated() {
            button.frame = NSRect(x: CGFloat(i) * width, y: 0, width: width, height: bounds.height)
        }
    }

    func setSelection(_ mode: LayoutMode) {
        selection = mode.availableMode
        if !buttons.contains(where: { window?.firstResponder === $0 }) { focusedMode = nil }
        for button in buttons {
            button.isSelected = button.mode == selection
            button.setAccessibilityValue(button.isSelected ? "Selected" : "Not selected")
        }
    }

    func acceptsFocus(on mode: LayoutMode) -> Bool {
        isInteractive && fullKeyboardAccess() && mode == (focusedMode ?? selection)
    }

    @objc private func choose(_ sender: MenuPanelModeButton) {
        guard isInteractive else { return }
        onSelect?(sender.mode)
    }

    func move(from mode: LayoutMode, by offset: Int) {
        guard isInteractive, let index = buttons.firstIndex(where: { $0.mode == mode }) else { return }
        let next = min(buttons.count - 1, max(0, index + offset))
        guard next != index else { return }
        let previous = focusedMode
        focusedMode = buttons[next].mode
        if window?.makeFirstResponder(buttons[next]) != true { focusedMode = previous }
    }
}

@MainActor final class MenuPanelModeButton: NSButton {
    let mode: LayoutMode
    weak var owner: MenuPanelModeControl?
    var isSelected = false { didSet { needsDisplay = true } }
    private(set) var isHovered = false
    static var titleFont: NSFont { .systemFont(ofSize: 13) }

    init(mode: LayoutMode) {
        self.mode = mode
        super.init(frame: .zero)
        title = mode.title
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .exterior
        setAccessibilityLabel(mode.title)
        setAccessibilityRole(.radioButton)
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    // This custom artwork uses OverlayButton's opaque shade/white-ink palette.
    // NSButton's automatic vibrancy would brighten that already-shaded fill.
    override var allowsVibrancy: Bool { false }
    override var acceptsFirstResponder: Bool { isEnabled && (owner?.acceptsFocus(on: mode) ?? false) }
    override var isHighlighted: Bool { didSet { needsDisplay = true } }
    override var isEnabled: Bool { didSet { needsDisplay = true } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; needsDisplay = true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: PopupGlass.controlRadius, yRadius: PopupGlass.controlRadius).fill()
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 123, 126: owner?.move(from: mode, by: -1)
        case 124, 125: owner?.move(from: mode, by: 1)
        case 49, 36, 76: performClick(nil)
        default: super.keyDown(with: event)
        }
    }

    func palette(pressed: Bool? = nil, hovered: Bool? = nil) -> (fill: NSColor?, ink: NSColor, overlay: NSColor?) {
        let overlay = (pressed ?? isHighlighted) ? OverlayButtonMetrics.pressedBlackOpacity
            : ((hovered ?? isHovered) && isEnabled ? OverlayButtonMetrics.hoverBlackOpacity : 0)
        return (isSelected ? PopupGlass.accentShadeColor : nil, isSelected ? .white : .labelColor,
                overlay > 0 ? NSColor.black.withAlphaComponent(overlay) : nil)
    }

    var fillRect: NSRect { isSelected ? bounds.insetBy(dx: 2, dy: 2) : bounds }
    var fillRadius: CGFloat { isSelected ? PopupGlass.controlRadius - 2 : PopupGlass.controlRadius }

    func contentRects() -> (glyph: NSRect, title: NSRect) {
        let size = (title as NSString).size(withAttributes: [.font: Self.titleFont])
        let canvas = LayoutModePicker.glyphSize
        let x = (bounds.width - canvas - LayoutModePicker.glyphSpacing - size.width) / 2
        return (NSRect(x: x, y: (bounds.height - canvas) / 2, width: canvas, height: canvas),
                NSRect(x: x + canvas + LayoutModePicker.glyphSpacing, y: (bounds.height - size.height) / 2,
                       width: size.width, height: size.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }
        if !isEnabled { context.cgContext.setAlpha(OverlayButtonMetrics.disabledOpacity) }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let colors = palette()
            let shape = NSBezierPath(roundedRect: fillRect, xRadius: fillRadius, yRadius: fillRadius)
            if let fill = colors.fill?.usingColorSpace(.sRGB) { fill.setFill(); shape.fill() }
            if let overlay = colors.overlay { overlay.setFill(); shape.fill() }
            let rects = contentRects()
            LayoutGlyph.mode(mode).stroke(in: context.cgContext, origin: rects.glyph.origin,
                                          canvasSize: rects.glyph.width, color: colors.ink.cgColor, flipped: isFlipped)
            (title as NSString).draw(in: rects.title, withAttributes: [.font: Self.titleFont, .foregroundColor: colors.ink])
        }
    }
}

struct MenuPanelControls: View {
    let hasAccessibilityPermission: Bool
    let activeMode: LayoutMode
    let contextDescription: String

    private var repairHelp: String {
        switch activeMode {
        case .tabbed: "Rebuild this desktop's panes and tabs from its current windows."
        case .bento: "Re-tile this desktop's windows into a clean Adaptive layout."
        case .manual, .linked:
            "Tile this display's windows with Adaptive. A single window moves to its configured placement; several windows switch the desktop to Adaptive."
        }
    }
    let snappingEnabled: Bool
    let setMode: ((LayoutMode) -> Void)?
    let setSnappingEnabled: ((Bool) -> Void)?
    let repairLayout: (() -> Void)?
    let openSetup: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var isInteractive: Bool {
        setMode != nil || setSnappingEnabled != nil || repairLayout != nil || openSetup != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !hasAccessibilityPermission {
                HStack {
                    Label {
                        Text("Accessibility required")
                    } icon: {
                        Image(systemName: MenuPanelRow.needsAccess.symbolName).foregroundStyle(.orange)
                    }
                    .labelStyle(.menuPanel)
                    Spacer()
                    Button("Setup…") { openSetup?() }
                        .controlSize(.small)
                }
            }

            // The icons need about 61 pt more than the text-only control. The label moves to its own
            // line and the picker takes the full width of the card.
            VStack(alignment: .leading, spacing: 6) {
                Label("Window mode", row: .windowMode)
                    .labelStyle(.menuPanel)
                    .font(.system(size: 12))
                MenuPanelModePicker(selection: Binding(get: { activeMode }, set: { setMode?($0) }),
                                    isInteractive: setMode != nil)
            }

            Label(contextDescription, row: .activeDisplay)
                .labelStyle(.menuPanel)
                .font(.system(size: 11))
                .foregroundStyle(PopupGlass.secondaryText)
                .lineLimit(1)
                .help(contextDescription)

            Toggle(isOn: Binding(get: { snappingEnabled }, set: { setSnappingEnabled?($0) })) {
                Label("Drag snapping", row: .dragSnapping).labelStyle(.menuPanel)
            }
            .toggleStyle(SettingsSwitchStyle())
            .controlSize(.small)
            .font(.system(size: 12))

            Button {
                repairLayout?()
            } label: {
                Label("Repair Layout", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 28)
            }
            .help(repairHelp)
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(!hasAccessibilityPermission)
        }
        .foregroundStyle(PopupGlass.secondaryText)
        .allowsHitTesting(isInteractive)
        .accessibilityHidden(!isInteractive)
        .chromePlate(
            colorScheme: colorScheme,
            highContrast: colorSchemeContrast == .increased
        )
    }
}

struct MenuPanelActionButton: View {
    let command: AppCommand
    var title: String?
    let shortcut: BetterTileCore.KeyboardShortcut?
    /// The panes of a Saved Layout, for its picture.
    var panes: [NormalizedRect]?
    /// The state of a switch or a mode. Nil for a command without one.
    var isOn: Bool?
    var isEnabled = true
    /// Why the command cannot run now.
    var problem: String?
    let perform: () -> Void

    private var name: String { title ?? command.title }
    private var state: String? {
        guard let isOn else { return nil }
        if case .mode = command { return isOn ? "Current" : nil }
        return isOn ? "On" : "Off"
    }

    var body: some View {
        Button(action: perform) {
            HStack(spacing: 8) {
                CommandGlyph(command: command, panes: panes)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let state {
                        HStack(spacing: 5) {
                            Text(state).font(.system(size: 11, weight: .medium))
                            if shortcut != nil { ShortcutLabel(shortcut: shortcut) }
                        }
                    } else {
                        ShortcutLabel(shortcut: shortcut)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: MenuPanelMetrics.tileHeight,
                   maxHeight: MenuPanelMetrics.tileHeight, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(ActionTileButtonStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(name)
        .accessibilityValue([state, shortcut?.displayText ?? "No shortcut"].compactMap { $0 }.joined(separator: ", "))
        .help(problem ?? name)
    }
}

/// The look of one action tile in the menu panel and in the Menu Bar page's reorder grid.
struct ActionTileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Tile(label: configuration.label, isPressed: configuration.isPressed)
    }

    private struct Tile: View {
        let label: Configuration.Label
        let isPressed: Bool
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isOnDarkPopupGlass) private var onDarkGlass
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var outline: RoundedRectangle { RoundedRectangle(cornerRadius: 8, style: .continuous) }

        private var edgeColor: Color {
            if isEnabled && isHovered { return .accentColor }
            return MenuChromePalette.cardBorder(for: colorScheme, increasedContrast: contrast == .increased)
        }

        var body: some View {
            label
                .foregroundStyle(PopupGlass.secondaryText)
                .background {
                    ZStack {
                        outline.fill(MenuChromePalette.raisedSurface(for: colorScheme, onDarkGlass: onDarkGlass))
                        if isEnabled {
                            outline.fill(ChromeButtonFeedback.tint(pressed: isPressed, hovered: isHovered))
                        }
                    }
                }
                .overlay { outline.strokeBorder(edgeColor, lineWidth: 1) }
                .opacity(isEnabled ? 1 : 0.5)
                .onHover { isHovered = $0 }
                .animation(ChromeButtonFeedback.hoverAnimation(reduceMotion: reduceMotion), value: isHovered)
                .animation(ChromeButtonFeedback.pressAnimation(reduceMotion: reduceMotion), value: isPressed)
        }
    }
}

struct ShortcutLabel: View {
    let shortcut: BetterTileCore.KeyboardShortcut?
    var emptyLabel = "No shortcut"
    var size: CGFloat = 11

    var body: some View {
        HStack(spacing: 4) {
            if let shortcut {
                if !shortcut.modifiers.isEmpty { Text(shortcut.modifiers.displayText) }
                Text(shortcut.keyLabel.uppercased())
            } else {
                Text(emptyLabel)
            }
        }
        .font(.system(size: size, weight: .medium))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shortcut?.displayText ?? emptyLabel)
    }
}

/// The Settings, Help and Quit buttons at the bottom of the menu panel.
///
/// The Menu Bar page preview passes no callback; the row then still draws but takes no
/// pointer input and is hidden from accessibility.
struct MenuPanelBottomBar: View {
    let openSettings: (() -> Void)?
    let openHelp: ((NSView) -> Void)?
    let quit: (() -> Void)?
    @State private var helpAnchor = NSView()

    private var isLive: Bool { openSettings != nil || openHelp != nil || quit != nil }

    var body: some View {
        HStack(spacing: 7) {
            BottomBarButton(title: "Settings", symbol: MenuPanelRow.settings.symbolName, run: openSettings)
            BottomBarButton(title: "Help", symbol: MenuPanelRow.help.symbolName, run: openHelp.map { open in { open(helpAnchor) } })
                .background { if openHelp != nil { MenuPanelMenuButton.MenuAnchor(view: helpAnchor) } }
            BottomBarButton(title: "Quit", symbol: MenuPanelRow.quit.symbolName, run: quit)
        }
        .frame(height: 30)
        .padding(.top, 2)
        .foregroundStyle(PopupGlass.secondaryText)
        .allowsHitTesting(isLive)
        .accessibilityHidden(!isLive)
    }

    private struct BottomBarButton: View {
        let title: String
        let symbol: String
        let run: (() -> Void)?
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            Button {
                run?()
            } label: {
                Label(title, systemImage: symbol)
                    .lineLimit(1)
                    .font(.system(size: 11, weight: .medium))
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .modifier(RaisedKeyFace(scheme: colorScheme, increasedContrast: contrast == .increased))
            }
            .buttonStyle(.plain)
        }
    }

    /// The rounded, hairline-edged plate behind a bottom-bar button; the whole plate is clickable.
    private struct RaisedKeyFace: ViewModifier {
        let scheme: ColorScheme
        let increasedContrast: Bool
        @Environment(\.isOnDarkPopupGlass) private var onDarkGlass

        private var plate: RoundedRectangle { RoundedRectangle(cornerRadius: 7, style: .continuous) }

        func body(content: Content) -> some View {
            content
                .overlay {
                    plate.strokeBorder(
                        MenuChromePalette.cardBorder(for: scheme, increasedContrast: increasedContrast),
                        lineWidth: 0.8)
                }
                .background {
                    plate.fill(MenuChromePalette.raisedSurface(for: scheme, onDarkGlass: onDarkGlass))
                }
                .contentShape(plate)
        }
    }
}

/// Own the scroll view in both hosts. An overlay scroller occupies the outer
/// gutter; document padding leaves the tiles aligned with the panel's chrome.
struct MenuPanelScrollView<Content: View>: NSViewRepresentable {
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> MenuPanelScrollHost<Content> {
        MenuPanelScrollHost(content: content())
    }

    func updateNSView(_ view: MenuPanelScrollHost<Content>, context: Context) {
        view.update(content: content())
    }
}

/// A transparent AppKit scroll view with a small scroller that hides between scrolls.
/// The menu panel's action area and the Menu Bar page's reorder grid both use it.
///
/// It scrolls only up and down. It keeps the scroller style macOS chooses, so "Show scroll bars:
/// Always" still shows a scroller. A legacy scroller narrows the clip view, so each user lays its
/// fixed-width tiles out again from `clipWidthChanged`.
class ChromelessScrollView: NSScrollView {
    /// Called after tiling whenever the clip view's width changes, for example when macOS switches
    /// between overlay and legacy scrollers.
    var clipWidthChanged: ((CGFloat) -> Void)?
    private var tiledClipWidth: CGFloat?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        contentView = VerticalOnlyClipView()
        drawsBackground = false
        borderType = .noBorder
        hasHorizontalScroller = false
        hasVerticalScroller = true
        autohidesScrollers = true
        automaticallyAdjustsContentInsets = false
        horizontalScrollElasticity = .none
        verticalScroller?.controlSize = .small
    }

    required init?(coder: NSCoder) { nil }

    override func tile() {
        super.tile()
        let width = contentView.bounds.width
        guard width > 0, width != tiledClipWidth else { return }
        tiledClipWidth = width
        clipWidthChanged?(width)
    }
}

/// A clip view that keeps its horizontal origin at zero, so sideways scrolling cannot shift the document.
final class VerticalOnlyClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposedBounds)
        bounds.origin.x = 0
        return bounds
    }

    /// `scroll(to:)` moves the origin without asking `constrainBoundsRect(_:)`.
    override func scroll(to newOrigin: NSPoint) {
        super.scroll(to: NSPoint(x: 0, y: newOrigin.y))
    }
}

final class MenuPanelScrollHost<Content: View>: ChromelessScrollView {
    private let host: NSHostingView<AnyView>
    private var content: Content
    /// The width the document fills: the clip view's width once tiled, the overlay width before.
    private var documentWidth = MenuPanelMetrics.gridWidth + MenuPanelMetrics.scrollContentInset * 2

    init(content: Content) {
        self.content = content
        host = NSHostingView(rootView: AnyView(EmptyView()))
        super.init(frame: .zero)
        documentView = host
        clipWidthChanged = { [weak self] width in
            guard let self else { return }
            documentWidth = width
            layOutDocument()
        }
        layOutDocument()
    }

    required init?(coder: NSCoder) { nil }

    func update(content: Content) {
        self.content = content
        layOutDocument()
    }

    private func layOutDocument() {
        let gutters = MenuPanelMetrics.gutters(clipWidth: documentWidth)
        host.rootView = AnyView(content
            .frame(width: MenuPanelMetrics.gridWidth)
            .padding(.leading, gutters.leading)
            .padding(.trailing, gutters.trailing))
        host.setFrameSize(NSSize(width: max(documentWidth, MenuPanelMetrics.gridWidth), height: host.fittingSize.height))
    }
}

/// The raised plate behind the menu panel's controls card.
private struct ChromePlate: ViewModifier {
    let colorScheme: ColorScheme
    let highContrast: Bool
    @Environment(\.isOnDarkPopupGlass) private var onDarkGlass

    func body(content: Content) -> some View {
        let plate = RoundedRectangle(cornerRadius: 10, style: .continuous)
        content
            .padding(10)
            .background(plate.fill(MenuChromePalette.raisedSurface(for: colorScheme, onDarkGlass: onDarkGlass)))
            .overlay(plate.strokeBorder(
                MenuChromePalette.cardBorder(for: colorScheme, increasedContrast: highContrast),
                lineWidth: 0.8))
    }
}

extension View {
    func chromePlate(colorScheme: ColorScheme, highContrast: Bool) -> some View {
        modifier(ChromePlate(colorScheme: colorScheme, highContrast: highContrast))
    }
}

struct WindowActionGlyph: View {
    let action: WindowAction
    private static var images: [WindowAction: NSImage] = [:]

    /// A template image also works in AppKit-backed Picker menus, where a
    /// Canvas label cannot reliably supply an NSMenuItem image.
    static func image(for action: WindowAction) -> Image {
        if let cached = images[action] { return Image(nsImage: cached) }
        let renderer = ImageRenderer(content:
            LayoutWheelActionGlyph(action: action, tint: .black, fontSize: 20)
                .frame(width: 30, height: 26)
        )
        renderer.scale = 2
        guard let image = renderer.nsImage else {
            return Image(systemName: action.layoutWheelSymbolName)
        }
        image.isTemplate = true
        images[action] = image
        return Image(nsImage: image)
    }

    var body: some View {
        Self.image(for: action)
            .frame(width: 30, height: 26)
            .accessibilityHidden(true)
    }
}
