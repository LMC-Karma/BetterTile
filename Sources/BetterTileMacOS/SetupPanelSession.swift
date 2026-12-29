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

#if DEBUG && (BETTERTILE_LOCAL_SETUP_LAYER || BETTERTILE_TEST_HOOKS)
/// The local experiment has no general window or desktop operations.
/// Tests inject these operations without loading SkyLight or ordering a window.
@MainActor struct SetupLayerOperations {
    let create: () -> UInt64
    let show: (UInt64) -> Void
    let attach: (UInt64, CGWindowID) -> Void
    let verify: (UInt64, CGWindowID) -> Bool
    let destroy: (UInt64) -> Void

    func open(panel: NSPanel, number: CGWindowID, desktops: Set<UInt64>) -> SetupPanelSession? {
        guard number != 0, !desktops.isEmpty else { return nil }
        let id = create()
        // Never show, hide or destroy a managed Space, even on an invalid reply.
        guard id != 0, id != .max, !desktops.contains(id) else { return nil }
        let session = SetupPanelSession(panel: panel, verify: { verify(id, number) }, release: { destroy(id) })
        show(id)
        attach(id, number)
        guard session.isAttached() else { session.close(); return nil }
        return session
    }
}
#endif

#if DEBUG && BETTERTILE_LOCAL_SETUP_LAYER
/// Opt-in only for the approved local macOS 26 and 27 Debug experiment.
/// See docs/SECURITY_DISCLOSURES.md. Release does not compile this bridge.
extension WindowCoordinator {
    static func makeLocalSetupSession(_ frame: CGRect) -> SetupPanelSession? {
        guard !UserDefaults.standard.bool(forKey: "disablePrivateAPIs"),
              [26, 27].contains(ProcessInfo.processInfo.operatingSystemVersion.majorVersion),
              let api = LocalSetupAPI.shared, let desktops = api.desktops() else { return nil }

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
        guard let number = CGWindowID(exactly: panel.windowNumber), number != 0,
              NSApp.window(withWindowNumber: panel.windowNumber) === panel,
              let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]],
              info.count == 1, info[0][kCGWindowOwnerPID as String] as? Int32 == getpid() else {
            panel.close()
            return nil
        }
        let ops = SetupLayerOperations(
            create: { api.create(api.connection, 1, nil) },
            show: { space in
                api.setLevel(api.connection, space, 0)
                api.show(api.connection, [NSNumber(value: space)] as CFArray)
            },
            attach: { space, window in
                api.place(api.connection, space, [NSNumber(value: window)] as CFArray, 0x7)
            },
            verify: { [weak panel] space, window in
                guard let panel, panel.windowNumber == Int(window),
                      !UserDefaults.standard.bool(forKey: "disablePrivateAPIs"),
                      let answer = api.membership(api.connection, 0xf, [NSNumber(value: window)] as CFArray)?.takeRetainedValue(),
                      CFArrayGetCount(answer) == 1 else { return false }
                let expected = NativeSpaceID(rawValue: space)
                return NativeDesktopObservationParser.membership(from: answer as NSArray, knownSpaceIDs: [expected]) == [expected]
            },
            destroy: { space in
                api.hide(api.connection, [NSNumber(value: space)] as CFArray)
                api.destroy(api.connection, space)
            }
        )
        let session = ops.open(panel: panel, number: number, desktops: desktops)
        if session == nil, panel.isVisible { panel.close() }
        return session
    }
}

@MainActor private struct LocalSetupAPI {
    typealias Connection = @convention(c) () -> Int32
    typealias Managed = @convention(c) (Int32) -> Unmanaged<CFArray>?
    typealias Create = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    typealias Level = @convention(c) (Int32, UInt64, Int32) -> Void
    typealias Visibility = @convention(c) (Int32, CFArray) -> Void
    typealias Place = @convention(c) (Int32, UInt64, CFArray, Int32) -> Void
    typealias Membership = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    typealias Destroy = @convention(c) (Int32, UInt64) -> Void

    static let shared = LocalSetupAPI()
    let connection: Int32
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
        connection = current()
        guard connection > 0 else { dlclose(image); return nil }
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

    func desktops() -> Set<UInt64>? {
        guard let screens = managed(connection)?.takeRetainedValue() as? [[String: Any]], !screens.isEmpty else { return nil }
        var result = Set<UInt64>()
        for screen in screens {
            guard let spaces = screen["Spaces"] as? [[String: Any]], !spaces.isEmpty else { return nil }
            for space in spaces {
                guard let id = NativeDesktopObservationParser.spaceID(from: space["id64"]) else { return nil }
                result.insert(id.rawValue)
            }
        }
        return result
    }
}
#endif
