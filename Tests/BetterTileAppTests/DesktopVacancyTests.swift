// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

/// A desktop without a picture says why. "No windows" needs proof.
@MainActor @Suite(.appTestApplication) struct DesktopVacancyTests {
    private let here = NativeSpaceID(rawValue: 2), away = NativeSpaceID(rawValue: 3)

    @Test(arguments: ["empty", "hidden app", "minimized", "minimized somewhere", "unreadable", "unseen member",
                      "ignored app", "server failed", "window without a desktop", "unread app here", "two minimized", "window"])
    func aPreviewClaimsOnlyWhatTheReadProves(_ state: String) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [here, away]
        f.system.desktopObservation?.desktopOrder[f.other.id] = [here, away]
        var second = f.system.windows[0]
        second.id = .init(rawValue: "42:1:7")
        var hidden = false, expected: DesktopVacancy? = .empty
        switch state {
        case "hidden app": hidden = true; expected = .noneVisible
        case "minimized", "two minimized":
            second.isMinimized = true
            f.system.windows.append(second)
            f.system.desktopObservation?.windowMembership[second.id] = [away]
            if state == "two minimized" {
                second.id = .init(rawValue: "42:1:8")
                f.system.windows.append(second)
                f.system.desktopObservation?.windowMembership[second.id] = [away]
            }
            expected = .minimized(state == "minimized" ? 1 : 2)
        case "minimized somewhere":
            second.isMinimized = true
            f.system.windows.append(second)
            expected = .noneVisible
        case "unreadable": f.system.unresolvedPickerSpaces[second.id] = away; expected = .unreadable
        case "unseen member": f.system.desktopObservation?.windowMembership[second.id] = [away]; expected = .unreadable
        case "ignored app":
            second.bundleIdentifier = "com.example.Ignored"
            f.model.configuration.applicationRules.set(.ignoreEverywhere, for: "com.example.Ignored")
            f.system.windows.append(second)
            f.system.desktopObservation?.windowMembership[second.id] = [away]
            expected = .unreadable
        case "server failed": f.system.unreadVisibleApplicationBundles = [""]; expected = .unreadable
        // Apps keep closed windows, which are on no desktop.
        case "window without a desktop":
            f.system.unlocatedPickerBundles = ["com.example.Editor"]
            f.system.omittedPickerProcesses = [99]
        // An app on screen here cannot hide a window on another desktop.
        case "unread app here": f.system.unreadVisibleApplicationBundles = ["com.example.Slow"]
        case "window":
            f.system.windows.append(second)
            f.system.desktopObservation?.windowMembership[second.id] = [away]
            expected = nil
        default: break
        }
        let source = try #require(f.model.observeWorkspace())
        let desktops = try #require(f.system.desktopObservation)
        let bar = try #require(DesktopBarSnapshot(display: f.other, observation: desktops, bindings: .init(), sessions: [], thumbnails: true))
        let content = try #require(DesktopPreviewContent(away, bar: bar, source: source, hiddenApps: { hidden }))
        #expect(content.item.vacancy == expected)
        #expect(content.members.isEmpty == (expected != nil))
        if expected != .empty { #expect(expected?.title != "No windows") }
        #expect(DesktopPreviewContent(here, bar: bar, source: source)?.item.vacancy == nil)
    }

    /// Layouts leave these windows out, so a layout without a window is no
    /// proof that the desktop is empty.
    @Test(arguments: ["none", "excluded", "fixed size", "floating", "minimized", "unread app"])
    func theModelMarksOnlyDesktopsWithoutAnyWindow(_ state: String) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let desktop = SavedLayoutDesktop(displayID: f.other.id, spaceID: here)
        #expect(!f.model.emptyDesktops.contains(desktop))
        switch state {
        case "excluded": f.model.configuration.applicationRules.set(.excludeFromBento, for: f.system.windows[0].bundleIdentifier ?? "")
        case "fixed size": f.system.windows[0].constraints.isMovable = false
        case "floating": f.system.windows[0].isFloating = true
        case "minimized": f.system.windows[0].isMinimized = true
        case "unread app":
            f.system.windows = []
            f.system.unreadVisibleApplicationBundles = ["com.example.Slow"]
        default: f.system.windows = []; f.system.desktopObservation?.windowMembership = [:]
        }
        f.model.watchdog()
        #expect(f.model.emptyDesktops.contains(desktop) == (state == "none" || state == "minimized"))
        guard state == "none" else { return }
        // Another desktop is in front now, and a window goes to the empty one.
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [here, away]
        f.system.desktopObservation?.currentSpaceByDisplay[f.other.id] = away
        f.model.watchdog()
        #expect(f.model.emptyDesktops.contains(desktop))
        f.system.desktopObservation?.windowMembership[.init(rawValue: "42:1:9")] = [here]
        f.model.watchdog()
        #expect(!f.model.emptyDesktops.contains(desktop))
    }

    // MARK: Pictures

    private static let screen = BTRect(x: 0, y: 0, width: 1600, height: 1000)

    private static func item(_ number: Int, vacancy: DesktopVacancy? = nil, frames: [BTRect] = [], current: Bool = false) -> DesktopBarItem {
        DesktopBarItem(desktop: .init(displayID: .init(rawValue: "A"), spaceID: .init(rawValue: UInt64(number))), number: number,
                       name: nil, current: current, mode: .bento, screen: screen, frames: frames, vacancy: vacancy)
    }

    private static func card(vacancy: DesktopVacancy?) -> some View {
        DesktopPreviewCard(item: item(3, vacancy: vacancy), ids: [], icons: [], thumbnails: nil) {}
            .frame(width: 288, height: DesktopPreviewCard.height)
    }

    private static let half = [BTRect(x: 0, y: 0, width: 800, height: 1000), BTRect(x: 800, y: 0, width: 800, height: 1000)]

    private func write(_ view: some View, dark: Bool, to url: URL) async throws {
        let backdrop = view.background(LinearGradient(colors: dark ? [.indigo.opacity(0.7), .black] : [.cyan.opacity(0.5), .orange.opacity(0.35)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: backdrop)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = OffscreenTestWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = host.appearance
        window.contentView = host
        defer { window.close() }
        for _ in 0..<5 { host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(30)) // real-time: only the opt-in picture export waits, for SwiftUI to draw its images
        }
        let scale = 2.0
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * scale), pixelsHigh: Int(host.bounds.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }
}
