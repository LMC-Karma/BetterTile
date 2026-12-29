// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore

/// One command owns a disposable panel. A result pill never inherits
/// the panel's desktop membership, including after a failed attachment.
@MainActor final class SetupPanelSession {
    let panel: NSPanel
    private let verify: () -> Bool
    private var release: (() -> Void)?

    init(panel: NSPanel, verify: @escaping () -> Bool, release: @escaping () -> Void) {
        self.panel = panel
        self.verify = verify
        self.release = release
    }

    func isAttached() -> Bool { release != nil && verify() }

    func close() {
        guard let release else { return }
        self.release = nil
        panel.orderOut(nil)
        panel.contentView = nil
        release()
        panel.close()
    }

    isolated deinit { close() }
}

/// Only the coordinator supplies live operations. Tests never need a WindowServer layer.
@MainActor struct SetupLayerOperations {
    let ownsPanel: (NSPanel, CGWindowID) -> Bool
    let create: () -> UInt64
    let show: (UInt64) -> Void
    let attach: (UInt64, CGWindowID) -> Void
    let verify: (UInt64, CGWindowID) -> Bool
    let destroy: (UInt64) -> Void

    /// Takes ownership of the disposable panel, even if it never becomes visible.
    func open(panel: NSPanel, number: CGWindowID, desktops: Set<UInt64>) -> SetupPanelSession? {
        guard number != 0, number != .max, !desktops.isEmpty, ownsPanel(panel, number) else {
            panel.close()
            return nil
        }
        let id = create()
        // Never show, hide or destroy a managed Space, even on an invalid reply.
        guard id > 0, id != UInt64(UInt32.max), id <= UInt64(Int64.max), !desktops.contains(id) else {
            panel.close()
            return nil
        }
        let session = SetupPanelSession(panel: panel, verify: { verify(id, number) }, release: { destroy(id) })
        show(id)
        // Check identity again at the only call that can move a window.
        guard ownsPanel(panel, number) else { session.close(); return nil }
        attach(id, number)
        guard session.isAttached() else { session.close(); return nil }
        return session
    }

    static func allowed(on major: Int, privateAPIsDisabled: Bool, panelLayerDisabled: Bool) -> Bool {
        (major == 26 || major == 27) && !privateAPIsDisabled && !panelLayerDisabled
    }

    /// Require a complete, internally consistent list, including each display's current Space.
    /// The panel needs every managed ID, even ones outside the user's regular desktop order.
    static func managedIDs(from displays: [[String: Any]]) -> Set<UInt64>? {
        guard !displays.isEmpty else { return nil }
        var aliases: [String: DisplayID] = [:]
        for display in displays {
            guard let name = display["Display Identifier"] as? String, !name.isEmpty, aliases[name] == nil else { return nil }
            aliases[name] = DisplayID(rawValue: name)
        }
        guard let topology = NativeDesktopObservationParser.topology(
            from: displays, expectedDisplayIDs: Set(aliases.values), displayAliases: aliases
        ) else { return nil }
        return Set(topology.knownSpacesByDisplay.values.flatMap { $0.map(\.rawValue) })
    }
}

/// The only writable SkyLight integration. See the scope and fallback in
/// docs/SECURITY_DISCLOSURES.md and the maintainer decision in issue #375.
extension WindowCoordinator {
    private static var allowsSetupLayer: Bool {
        SetupLayerOperations.allowed(
            on: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
            privateAPIsDisabled: UserDefaults.standard.bool(forKey: "disablePrivateAPIs"),
            panelLayerDisabled: UserDefaults.standard.bool(forKey: "disableSetupPanelLayer")
        )
    }

    static func makeSetupSession(_ frame: CGRect) -> SetupPanelSession? {
        guard allowsSetupLayer, !frame.isEmpty, frame.isFiniteForSetup,
              let api = SetupPanelAPI.shared else { return nil }
        let connection = api.current()
        guard connection > 0,
              let screens = api.managed(connection)?.takeRetainedValue() as? [[String: Any]],
              let desktops = SetupLayerOperations.managedIDs(from: screens) else { return nil }

        // Order a new, transparent, click-through panel first. AppKit can
        // assign a window number before WindowServer knows that window.
        let panel = OverlayPanel(frame: frame, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        CATransaction.flush()
        guard let number = CGWindowID(exactly: panel.windowNumber) else {
            panel.close()
            return nil
        }
        let ops = SetupLayerOperations(
            ownsPanel: { candidate, window in
                guard candidate === panel, candidate.windowNumber == Int(window),
                      NSApp.window(withWindowNumber: Int(window)) === candidate,
                      allowsSetupLayer, api.current() == connection,
                      let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]],
                      rows.count == 1, rows[0][kCGWindowNumber as String] as? CGWindowID == window,
                      rows[0][kCGWindowOwnerPID as String] as? pid_t == getpid() else { return false }
                return true
            },
            create: { api.create(connection, 1, nil) },
            show: { space in
                api.setLevel(connection, space, 0)
                api.show(connection, [NSNumber(value: space)] as CFArray)
            },
            attach: { space, window in
                api.place(connection, space, [NSNumber(value: window)] as CFArray, 0x7)
            },
            verify: { [weak panel] space, window in
                guard let panel, panel.windowNumber == Int(window),
                      NSApp.window(withWindowNumber: Int(window)) === panel,
                      allowsSetupLayer, api.current() == connection,
                      let answer = api.membership(connection, 0xf, [NSNumber(value: window)] as CFArray)?.takeRetainedValue(),
                      CFArrayGetCount(answer) == 1 else { return false }
                let expected = NativeSpaceID(rawValue: space)
                return NativeDesktopObservationParser.membership(from: answer as NSArray, knownSpaceIDs: [expected]) == [expected]
            },
            destroy: { space in
                // A changed connection no longer owns this ID. Turning the switch off
                // must still permit teardown on the connection that created the panel.
                guard api.current() == connection else { return }
                api.hide(connection, [NSNumber(value: space)] as CFArray)
                api.destroy(connection, space)
            }
        )
        return ops.open(panel: panel, number: number, desktops: desktops)
    }
}

private extension CGRect {
    var isFiniteForSetup: Bool { minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite }
}

@MainActor private struct SetupPanelAPI {
    typealias Connection = @convention(c) () -> Int32
    typealias Managed = @convention(c) (Int32) -> Unmanaged<CFArray>?
    typealias Create = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    typealias Level = @convention(c) (Int32, UInt64, Int32) -> Void
    typealias Visibility = @convention(c) (Int32, CFArray) -> Void
    typealias Place = @convention(c) (Int32, UInt64, CFArray, Int32) -> Void
    typealias Membership = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    typealias Destroy = @convention(c) (Int32, UInt64) -> Void

    static let shared = SetupPanelAPI()
    let current: Connection
    let managed: Managed
    let create: Create
    let setLevel: Level
    let show: Visibility
    let place: Place
    let membership: Membership
    let hide: Visibility
    let destroy: Destroy

    private init?() {
        guard let image = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LOCAL | RTLD_LAZY) else { return nil }
        func load<T>(_ symbol: String) -> T? {
            guard let address = dlsym(image, symbol) else { return nil }
            return unsafeBitCast(address, to: T.self)
        }
        // Resolve cleanup first, along with every other call, before creating anything.
        guard let current: Connection = load("SLSMainConnectionID"),
              let managed: Managed = load("SLSCopyManagedDisplaySpaces"),
              let hide: Visibility = load("SLSHideSpaces"),
              let destroy: Destroy = load("SLSSpaceDestroy"),
              let create: Create = load("SLSSpaceCreate"),
              let setLevel: Level = load("SLSSpaceSetAbsoluteLevel"),
              let show: Visibility = load("SLSShowSpaces"),
              let place: Place = load("SLSSpaceAddWindowsAndRemoveFromSpaces"),
              let membership: Membership = load("SLSCopySpacesForWindows") else {
            dlclose(image)
            return nil
        }
        self.current = current
        self.managed = managed
        self.hide = hide
        self.destroy = destroy
        self.create = create
        self.setLevel = setLevel
        self.show = show
        self.place = place
        self.membership = membership
        // Keep this one image loaded for the lifetime of the shared entry points.
    }
}
