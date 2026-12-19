// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import SwiftUI
import BetterTileCore
import BetterTileMacOS
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication) struct WindowPreviewAccessTests {
    private typealias Target = WindowThumbnailProvider.Target

    private func pixel() throws -> CGImage {
        try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
    }

    private func rows(_ count: Int) -> [WindowID: Target] {
        Dictionary(uniqueKeysWithValues: (1...count).map {
            (WindowID(rawValue: "row-\($0)"), Target(number: UInt32($0), pid: 42, bundleID: "test.app"))
        })
    }

    @Test func statusReflectsTheMacGrantWithoutEnablingOrRequestingPictures() async {
        let defaults = MemoryDefaults()
        var requests = 0
        var grant = true
        let access = WindowPreviewAccess(defaults: defaults, preflight: { grant }, request: { requests += 1; return false })
        #expect(access.status == "Checking…")
        await access.checkStatus()
        #expect(access.status == "Granted" && !access.enabled && !access.requested)
        grant = false
        await access.checkStatus()
        #expect(access.status == "Not granted" && !access.enabled)
        #expect(requests == 0 && !defaults.bool(forKey: "BetterTileWindowThumbnails"))
    }

    @Test func olderPreviewConsentOnlyCoversCurrentDesktopsUntilExplicitlyExpanded() async throws {
        let defaults = MemoryDefaults()
        let id = WindowID(rawValue: "remote")
        let target = Target(number: 7, pid: 42, bundleID: "test.app", otherDesktop: .init(rawValue: 5))
        defaults.set(true, forKey: "BetterTileWindowThumbnails")
        let access = WindowPreviewAccess(defaults: defaults, preflight: { true })
        #expect(access.requested && !access.includeOtherDesktops)
        var calls = 0
        let image = try pixel()
        var completion: WindowThumbnails.Receiver?
        func panel() -> WindowThumbnails {
            WindowThumbnails(access: access, targets: [id: target], verify: { _, _ in true }) { batch, receive in
                calls += 1
                completion = receive
                for item in batch { receive(item, image) }
            }
        }
        let old = panel()
        old.show(id, visible: true)
        await old.finishRequests()
        #expect(!old.hasTarget(id) && calls == 0 && old.images.isEmpty)
        old.close()
        access.setOtherDesktops(true)
        #expect(WindowPreviewAccess(defaults: defaults).includeOtherDesktops)
        let expanded = panel()
        expanded.show(id, visible: true)
        await expanded.finishRequests()
        #expect(calls == 1 && expanded.images[id] != nil)
        access.setOtherDesktops(false)
        completion?(target, image)
        #expect(expanded.images.isEmpty && !expanded.hasTarget(id))
        #expect(access.enabled && !WindowPreviewAccess(defaults: defaults).includeOtherDesktops)
        expanded.close()
    }

    @Test(arguments: [false, true])
    func turningOffRemotePicturesKeepsLocalPicturesVisible(duringCapture: Bool) async throws {
        let access = WindowPreviewAccess(preflight: { true })
        access.enable()
        let local = WindowID(rawValue: "local"), remote = WindowID(rawValue: "remote")
        let here = Target(number: 1, pid: 42, bundleID: "test.app")
        let away = Target(number: 2, pid: 42, bundleID: "test.app", otherDesktop: .init(rawValue: 5))
        let image = try pixel()
        var batches: [[Target]] = []
        var first: WindowThumbnails.Receiver?
        let panel = WindowThumbnails(access: access, targets: [local: here, remote: away],
                                     verify: { _, _ in true }) { batch, receive in
            batches.append(batch)
            if first == nil {
                first = receive
                receive(away, image)
                if duringCapture {
                    access.setOtherDesktops(false)
                    #expect(Task.isCancelled)
                    return
                }
            }
            receive(here, image)
        }
        defer { panel.close() }
        panel.show(local, visible: true)
        panel.show(remote, visible: true)
        await panel.finishRequests()
        if !duringCapture {
            #expect(panel.images.count == 2)
            access.setOtherDesktops(false)
        }
        #expect(panel.hasTarget(local) && !panel.hasTarget(remote))
        #expect(panel.images[local] != nil && panel.images[remote] == nil)
        #expect(batches == (duringCapture ? [[here, away], [here]] : [[here, away]]))
        access.setOtherDesktops(true)
        first?(away, image)
        #expect(panel.images[remote] == nil)
        access.disable()
        #expect(panel.images.isEmpty)
    }

    @Test func displayingPicturesDoesNotRunTheSettingsPermissionCheck() async throws {
        var checks = 0
        var captureChecks = 0
        let access = WindowPreviewAccess(preflight: { checks += 1; return true },
                                         captureCheck: { captureChecks += 1; return true })
        access.enable()
        checks = 0
        let targets = rows(2)
        let image = try pixel()
        let session = WindowThumbnails(access: access, targets: targets, verify: { _, _ in true }) { batch, receive in
            for target in batch { receive(target, image) }
        }
        defer { session.close() }
        for id in targets.keys { session.show(id, visible: true) }
        await session.finishRequests()
        #expect(session.images.count == 2)
        #expect(checks == 0)
        #expect(captureChecks >= 1)
    }

    @MainActor private final class PermissionInterruption {
        var run: () -> Void = {}
    }

    @Test(arguments: [false, true])
    func anOldGrantCannotUndoOptOutOrRevocation(disable: Bool) async {
        var grant = true
        let interrupt = PermissionInterruption()
        let access = WindowPreviewAccess(preflight: { grant }, captureCheck: {
            let old = grant
            interrupt.run()
            await Task.yield()
            return old
        })
        access.enable()
        interrupt.run = { [weak access] in
            grant = false
            if disable { access?.disable() }
            else { access?.refresh() }
        }
        #expect(!(await access.refreshForCapture()))
        #expect(!access.enabled)
        #expect(access.requested != disable)
    }

    @Test func cancellingAPermissionCheckDoesNotClearNewRows() async throws {
        var checks = 0
        let interrupt = PermissionInterruption()
        let access = WindowPreviewAccess(preflight: { true }, captureCheck: {
            checks += 1
            if checks == 1 {
                interrupt.run()
                await Task.yield()
                return false
            }
            return true
        })
        access.enable()
        let targets = rows(2)
        let ids = targets.keys.sorted()
        let image = try pixel()
        var requested: [Target] = []
        let session = WindowThumbnails(access: access, targets: targets, verify: { _, _ in true }) { batch, receive in
            requested += batch
            for target in batch { receive(target, image) }
        }
        defer { session.close() }
        interrupt.run = { [weak session] in
            session?.show(ids[0], visible: false)
            session?.show(ids[1], visible: true)
        }
        session.show(ids[0], visible: true)
        await session.finishRequests()
        #expect(access.enabled)
        let expected = try #require(targets[ids[1]])
        #expect(requested == [expected])
        #expect(session.images[ids[1]] != nil)
    }

    @Test func aPendingGrantShowsNoPicturesAndNeverStartsCapture() async throws {
        let access = WindowPreviewAccess(preflight: { false }, captureCheck: { false })
        access.enable()
        let targets = rows(1)
        let session = WindowThumbnails(access: access, targets: targets, verify: { _, _ in
            Issue.record("Denied capture should not reach window verification")
            return false
        }) { _, _ in Issue.record("Denied capture reached the provider") }
        defer { session.close() }
        for id in targets.keys { session.show(id, visible: true) }
        await session.finishRequests()
        #expect(access.requested && !access.enabled)
        #expect(session.images.isEmpty)
    }

    @Test func failedSnapshotsCannotStarveLaterVisibleRows() async throws {
        let access = WindowPreviewAccess(preflight: { true })
        access.enable()
        let targets = rows(27)
        let ids = targets.keys.sorted()
        let image = try pixel()
        var batches: [[Target]] = []
        let session = WindowThumbnails(access: access, targets: targets, verify: { _, _ in true }) { batch, receive in
            batches.append(batch)
            if batches.count > 1 {
                for target in batch { receive(target, image) }
            }
        }
        defer { session.close() }
        for id in ids { session.show(id, visible: true) }
        await session.finishRequests()
        #expect(batches.map(\.count) == [12, 12, 3])
        #expect(Set(batches.joined()) == Set(targets.values))
        #expect(Set(session.images.keys) == Set(ids.dropFirst(12)))
    }

    @Test func scrollingRetainsAnInFlightRowAndRejectsARecycledRowsOldImage() async throws {
        let access = WindowPreviewAccess(preflight: { true })
        access.enable()
        let targets = rows(3)
        let ids = targets.keys.sorted()
        let image = try pixel()
        var batches: [[Target]] = []
        weak var panel: WindowThumbnails?
        let session = WindowThumbnails(access: access, targets: targets, verify: { _, _ in true }) { batch, receive in
            batches.append(batch)
            if batches.count == 1 {
                panel?.show(ids[1], visible: false)
                panel?.show(ids[1], visible: true)
                panel?.show(ids[2], visible: true)
                for target in batch { receive(target, image) }
                #expect(panel?.images[ids[0]] != nil)
                #expect(panel?.images[ids[1]] == nil)
            } else {
                for target in batch { receive(target, image) }
            }
        }
        panel = session
        defer { session.close() }
        for id in ids.prefix(2) { session.show(id, visible: true) }
        await session.finishRequests()
        #expect(batches.map(\.count) == [2, 2])
        #expect(session.images.count == 3)
    }

    @Test(arguments: [false, true])
    func turningOffOrRevokingClearsImagesAndInvalidatesOldCallbacks(disable: Bool) async throws {
        var granted = true
        let access = WindowPreviewAccess(preflight: { granted })
        access.enable()
        let targets = rows(1)
        let (id, target) = try #require(targets.first)
        let image = try pixel()
        var callback: WindowThumbnails.Receiver?
        let session = WindowThumbnails(access: access, targets: targets, verify: { _, _ in true }) { _, receive in
            callback = receive
            receive(target, image)
        }
        defer { session.close() }
        session.show(id, visible: true)
        await session.finishRequests()
        #expect(session.images.count == 1)
        if disable { access.disable() }
        else { granted = false; access.refresh() }
        #expect(session.images.isEmpty)
        granted = true
        access.enable()
        callback?(target, image)
        #expect(session.images.isEmpty)
    }

    @Test func anEmptyListCancelsWorkAndRefillsAfterTheOldBatchExits() async throws {
        let access = WindowPreviewAccess(preflight: { true })
        access.enable()
        let targets = rows(1)
        let (id, target) = try #require(targets.first)
        let image = try pixel()
        var attempts = 0
        weak var panel: WindowThumbnails?
        let session = WindowThumbnails(access: access, targets: targets, verify: { _, _ in true }) { _, receive in
            attempts += 1
            if attempts == 1 {
                panel?.show(id, visible: false)
                #expect(Task.isCancelled)
                panel?.show(id, visible: true)
                await Task.yield()
                receive(target, image)
                #expect(panel?.images.isEmpty == true)
            } else {
                #expect(!Task.isCancelled)
                receive(target, image)
            }
        }
        panel = session
        defer { session.close() }
        session.show(id, visible: true)
        await session.finishRequests()
        #expect(attempts == 2)
        #expect(session.images[id] != nil)
    }

    @Test func deniedAccessNeverPromptsOnRefreshOrRelaunch() throws {
        let defaults = MemoryDefaults()
        var requests = 0
        var grant = false
        func access() -> WindowPreviewAccess {
            WindowPreviewAccess(defaults: defaults, preflight: { grant }, request: { requests += 1; return false })
        }
        let first = access()
        #expect(!first.refresh())
        #expect(requests == 0)
        first.enable()
        #expect(first.requested && !first.enabled)
        let next = access()
        for _ in 0..<8 { #expect(!next.refresh()) }
        #expect(requests == 1)
        grant = true
        #expect(next.refresh())
        var clears = 0
        next.invalidate = { clears += 1 }
        grant = false
        #expect(!next.refresh())
        #expect(clears == 1)
        next.disable()
        grant = true
        #expect(!access().refresh())
        #expect(requests == 1)
    }

    @Test(.settingsUI) func finishingSetupKeepsAnExplicitPreviewRequestUntilMacOSResponds() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        f.model.windowPreviews.enable()
        try #require(f.model.windowPreviews.requested && !f.model.windowPreviews.enabled)
        var closed = false
        let view = SetupAssistantView(model: f.model, initialPage: .previews) { closed = true }
        let host = NSHostingView(rootView: view.environment(\.accessibilityEnabled, true))
        host.frame = NSRect(x: 0, y: 0, width: 760, height: 712)
        let window = OffscreenTestWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        var finish: NSObject?
        try await waitForSettingsUI("Finish Setup", in: host) {
            finish = AXProbe.all(under: host).first {
                AXProbe.role($0) == NSAccessibility.Role.button.rawValue && AXProbe.label($0).hasPrefix("Start ")
            }
            return finish != nil
        }
        let button = try #require(finish)
        #expect(AXProbe.label(button) != "Start Without Previews")
        #expect(AXProbe.press(button))
        #expect(closed)
        #expect(f.model.windowPreviews.requested && !f.model.windowPreviews.enabled)
    }

    @Test func setupCanFinishWithoutCaptureAndNeverConfusesTheTwoPermissions() {
        let access = WindowPreviewAccess(preflight: { true }, request: { Issue.record("Unexpected prompt"); return false })
        #expect(!access.refresh())
        #expect(SetupPage.previews.afterPermissionChange(granted: true) == .previews)
        #expect(SetupPage.previews.afterPermissionChange(granted: false) == .accessibility)
        let host = NSHostingView(rootView: WindowPreviewControls(access: access).frame(width: 420))
        host.layoutSubtreeIfNeeded()
        #expect(!access.enabled)
        access.enable()
        #expect(access.enabled)
        access.disable()
        #expect(!access.enabled)
    }

    @Test(arguments: [false, true])
    func exampleAndPermissionControlsFitSetupWithoutRequestingAccess(opaque: Bool) {
        let access = WindowPreviewAccess(request: { Issue.record("Unexpected prompt"); return false })
        let host = NSHostingView(rootView: HStack(spacing: 28) {
            WindowPreviewExample()
            WindowPreviewControls(access: access)
        }
        .environment(\._accessibilityReduceTransparency, opaque)
        .frame(width: 636))
        #expect(host.fittingSize.width == 636)
        #expect(host.fittingSize.height > 0)
        #expect(!access.requested)
    }

    @Test func dismissedOrReusedTargetsCannotPublishLatePictures() async throws {
        let access = WindowPreviewAccess(preflight: { true })
        access.enable()
        let target = WindowThumbnailProvider.Target(number: 17, pid: 42, bundleID: "example.app")
        let id = WindowID(rawValue: "42:1:2")
        @MainActor final class Identity { var valid = true }
        let identity = Identity()
        var receive: WindowThumbnails.Receiver?
        let session = WindowThumbnails(access: access, targets: [id: target], verify: { _, _ in identity.valid }) { targets, callback in
            #expect(targets == [target])
            receive = callback
        }
        defer { session.close() }
        session.show(id, visible: true)
        await session.finishRequests()
        let deliver = try #require(receive)
        let pixel = try pixel()
        identity.valid = false
        deliver(target, pixel)
        #expect(session.images.isEmpty)
        identity.valid = true
        deliver(target, pixel)
        #expect(session.images[id] != nil)
        session.show(id, visible: false)
        deliver(target, pixel)
        #expect(session.images.isEmpty)
        session.close()
        deliver(target, pixel)
        #expect(session.images.isEmpty)
    }

    @Test func openingOrScrollingWithAccessOffNeverEnumeratesWindows() async throws {
        let id = WindowID(rawValue: "42:1:1")
        let session = WindowThumbnails(access: .init(), targets: [id: .init(number: 1, pid: 42, bundleID: "test")],
                                       verify: { _, _ in Issue.record("Unexpected verification"); return true }) { _, _ in
            Issue.record("Unexpected capture")
        }
        session.show(id, visible: true)
        await session.finishRequests()
        session.close()
    }
}
