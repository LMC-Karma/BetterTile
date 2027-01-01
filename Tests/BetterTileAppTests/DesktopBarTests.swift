// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import BetterTileTestSupport
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication) struct DesktopBarTests {

    @Test func theLiveChevronShrinksThePanelThenOpensOnTheSameHost() async throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        var presented: NSPanel?
        let panels = WorkspacePanels(present: { presented = $0; return true }, switcherArea: { _ in nil },
                                     observeClicks: { _ in {} })
        let runtime = WorkspaceRuntime(model: f.model, panels: panels)
        defer { runtime.stop() }
        runtime.setShowsChevron(true)
        f.system.desktopObservation?.desktopOrder[f.other.id] = [.init(rawValue: 2)]
        let main = try #require(NSScreen.screens.first?.frame)
        let dock = BTRect(x: 1200, y: 730, width: 600, height: 60)
        #expect(runtime.placeDesktopBar(dock: dock, main: main, refresh: true))
        let panel = try #require(presented)
        let clip = try #require(panel.contentView as? WorkspaceControlClipView)
        let host = try #require(clip.hostedView as? NSHostingView<AnyView>)
        host.rootView = AnyView(host.rootView.environment(\.accessibilityEnabled, true))
        let expanded = panel.frame
        func button(_ name: String) -> NSObject? {
            AXProbe.all(under: host).first {
                AXProbe.role($0) == NSAccessibility.Role.button.rawValue && AXProbe.label($0) == name
            }
        }
        for _ in 0..<2 {
            try await waitForSettingsUI("the expanded bar", in: host) {
                panel.frame == expanded && button("Collapse Desktop Bar") != nil
            }
            #expect(AXProbe.press(try #require(button("Collapse Desktop Bar"))))
            try await waitForSettingsUI("the folded bar", in: host) {
                panel.frame.width == 60 && button("Expand Desktop Bar") != nil
            }
            #expect(runtime.switching.barFolded)
            #expect(panel.frame.minX == expanded.minX && panel.frame.height == 42 && panel.frame.midY == expanded.midY)
            #expect(!panel.ignoresMouseEvents && clip.hostedView === host && host.frame.size == expanded.size)
            #expect(AXProbe.press(try #require(button("Expand Desktop Bar"))))
            #expect(!runtime.switching.barFolded && panel.frame == expanded)
        }
        #expect(f.system.frameWriteCounts.isEmpty && f.system.applicationActivations.isEmpty)
    }

    @Test func numbersRequireUniqueOwnershipAndCompleteOrderIncludingFullscreenSpaces() throws {
        let display = DisplayID(rawValue: "dock")
        let other = DisplayID(rawValue: "other")
        let frame = BTRect(x: 0, y: 0, width: 1200, height: 800)
        let screen = DisplaySnapshot(id: display, frame: frame, visibleFrame: frame, scaleFactor: 2)
        let here = NativeSpaceID(rawValue: 9), full = NativeSpaceID(rawValue: 4), away = NativeSpaceID(rawValue: 3)
        var observation = NativeDesktopObservation(currentSpaceByDisplay: [display: here],
            knownSpacesByDisplay: [display: [here, full, away]], fullscreenSpaceIDs: [full])
        func snapshot() -> DesktopBarSnapshot? {
            DesktopBarSnapshot(display: screen, observation: observation, bindings: .init(), sessions: [], thumbnails: false)
        }
        #expect(snapshot() == nil)
        observation.desktopOrder[display] = [away, here]
        #expect(snapshot() == nil)
        observation.desktopOrder[display] = [away, full, here]
        let bar = try #require(snapshot())
        #expect(bar.items.map(\.label) == ["Desktop 1", "Desktop 2"])
        #expect(bar.items.map(\.current) == [false, true])
        #expect(bar.navigation.destination(away, in: bar.navigation) == away)
        observation.currentSpaceByDisplay[other] = away
        #expect(snapshot() == nil)
    }

    @Test func missingOrderExplainsTheFallbackAndRestoresTheChosenStyleWhenOrderReturns() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let panels = WorkspacePanels(present: { _ in true }, switcherArea: { _ in nil }, observeClicks: { _ in {} })
        let runtime = WorkspaceRuntime(model: f.model, panels: panels)
        defer { runtime.stop() }
        runtime.setDesktopBarStyle(.thumbnails)
        let main = NSRect(x: 0, y: 0, width: 1000, height: 800)
        let dock = BTRect(x: 1200, y: 740, width: 600, height: 60)
        let reads = f.system.completeSweepCount
        f.system.desktopObservation?.desktopOrder[f.other.id] = nil
        #expect(runtime.placeDesktopBar(dock: dock, main: main, refresh: true))
        #expect(runtime.switching.barNotice?.contains("desktop order") == true)
        #expect(runtime.barStyle == .thumbnails)
        f.system.desktopObservation?.desktopOrder[f.other.id] = [.init(rawValue: 2)]
        #expect(runtime.placeDesktopBar(dock: dock, main: main, refresh: true))
        #expect(runtime.switching.barNotice == nil)
        #expect(runtime.barStyle == .thumbnails)
        #expect(f.system.completeSweepCount == reads)
    }

    @Test(arguments: [false, true])
    func aMagnifyingTileKeepsTheOpenPreviewAndItsControl(full: Bool) throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        var presentations: [NSPanel] = []
        let panels = WorkspacePanels(present: { presentations.append($0); return false }, switcherArea: { _ in nil },
                                     observeClicks: { _ in {} })
        let runtime = WorkspaceRuntime(model: f.model, panels: panels)
        defer { runtime.stop() }
        runtime.switching.hoverApps = true
        let main = NSRect(x: 0, y: 0, width: 1000, height: 800)
        let dock = BTRect(x: full ? 1008 : 1200, y: 740, width: full ? 984 : 600, height: 60)
        let tile = BTRect(x: 1390, y: 700, width: 100, height: 100)
        let area = try #require(DockPreviewArea(dock: dock, display: f.other, tile: tile))
        try #require(runtime.placeDesktopBar(dock: dock, main: main, refresh: true, tile: tile))
        runtime.showAppPreview("com.example.Test", in: area, anchor: tile.center, main: main, tile: tile)
        let preview = try #require(presentations.last)
        let content = try #require(preview.contentView)
        let count = presentations.count
        let sweeps = f.system.completeSweepCount
        let enlarged = BTRect(x: 1386, y: 692, width: 108, height: 108)
        #expect(runtime.placeDesktopBar(dock: dock, main: main, refresh: false, tile: enlarged))
        #expect(preview.contentView === content)
        let bottom = Double(main.maxY) - enlarged.minY + DockWindowPreviewLayout.clearance
        #expect(Double(preview.frame.minY) == bottom)
        #expect(Double(preview.frame.midX) == enlarged.midX)
        #expect(presentations.count == count)
        #expect(runtime.drawerRows != nil)
        let largerDock = BTRect(x: 1008, y: 630, width: 984, height: 170)
        #expect(runtime.placeDesktopBar(dock: largerDock, main: main, refresh: false))
        #expect(preview.contentView == nil)
        #expect(f.system.completeSweepCount == sweeps)
    }

    @Test func barUsesTheDockDisplayWithoutAnInventoryReadAndRejectsStaleClicks() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let secondary = f.other.id
        let here = NativeSpaceID(rawValue: 2), remote = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation?.knownSpacesByDisplay[secondary] = [here, remote]
        f.system.desktopObservation?.desktopOrder[secondary] = [here, remote]
        let runtime = WorkspaceRuntime(model: f.model, secureInputEnabled: { false })
        let count = f.system.completeSweepCount
        let observation = try #require(f.model.desktopBarTopology(displays: f.system.availableDisplays))
        let desktop = SavedLayoutDesktop(displayID: secondary, spaceID: here)
        let assigned = runtime.bindings.assign(name: "Writing", to: desktop, observation: observation)
        _ = try #require(assigned)
        let bar = try #require(DesktopBarSnapshot(display: f.other, observation: observation,
            bindings: runtime.bindings, sessions: [], thumbnails: false))
        #expect(bar.items.map(\.title) == ["Writing", "Desktop 2"])
        #expect(bar.items.map(\.current) == [true, false])
        #expect(bar.navigation.destination(here, in: bar.navigation) == nil)
        #expect(bar.navigation.destination(remote, in: bar.navigation) == remote)
        f.system.desktopObservation?.desktopOrder[secondary] = [remote, here]
        let changed = try #require(f.model.navigationOrigin(on: secondary))
        #expect(bar.navigation.destination(remote, in: changed.1) == nil)
        runtime.visitDesktop(remote, from: bar)
        #expect(f.model.statusMessage?.contains("desktops changed") == true, "\(f.model.statusMessage ?? "-")")
        #expect(f.system.completeSweepCount == count)
        #expect(f.system.raiseRequests.isEmpty)
        #expect(f.system.frameWriteCounts.isEmpty)
        #expect(f.system.applicationActivations.isEmpty)
        #expect(f.model.savedLayoutApplier?.lastRun == nil)
    }

    @Test func hoverVerifiesOwnershipAndOnlyDrawsFramesOnThatDesktop() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let space = NativeSpaceID(rawValue: 2), remote = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [space, remote]
        f.system.desktopObservation?.desktopOrder[f.other.id] = [space, remote]
        let original = f.system.windows[0]
        for index in 1...4 {
            var extra = original
            extra.id = .init(rawValue: "42:1:\(index + 1)")
            if index == 4 { extra.isMinimized = true }
            f.system.windows.append(extra)
            if index != 3 {
                f.system.desktopObservation?.windowMembership[extra.id] = index == 1 ? [remote]
                    : index == 2 ? [space, remote] : [space]
            }
        }
        let desktop = try #require(f.system.desktopObservation)
        let bar = try #require(DesktopBarSnapshot(display: f.other, observation: desktop, bindings: .init(),
                                                  sessions: [], thumbnails: true))
        let count = f.system.completeSweepCount
        let source = try #require(f.model.observeWorkspace())
        let content = try #require(DesktopPreviewContent(space, bar: bar, source: source))
        #expect(content.members.map(\.id) == [original.id])
        #expect(content.item.frames == [original.frame])
        #expect(DesktopPreviewContent(remote, bar: bar, source: source)?.members.map(\.id) == [f.system.windows[1].id])
        #expect(f.system.completeSweepCount == count + 1)
        #expect(f.system.raiseRequests.isEmpty)
        #expect(f.system.frameWriteCounts.isEmpty)
        f.system.desktopObservation?.desktopOrder[f.other.id] = [remote, space]
        let changed = try #require(f.model.observeWorkspace())
        #expect(DesktopPreviewContent(remote, bar: bar, source: changed) == nil)
    }

    @Test func pickerDrawerAndAppHoverShareScopeAndResolveDisplayNamesOnce() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let defaults = MemoryDefaults()
        let runtime = WorkspaceRuntime(model: f.model, defaults: defaults)
        let current = NativeSpaceID(rawValue: 2), remote = NativeSpaceID(rawValue: 9)
        let display = f.other.id
        for sequence in 2...3 {
            var window = f.system.windows[0]
            window.id = .init(rawValue: "42:1:\(sequence)")
            f.system.windows.append(window)
            f.system.desktopObservation?.windowMembership[window.id] = [remote]
        }
        f.system.desktopObservation?.knownSpacesByDisplay[display] = [current, remote]
        f.system.desktopObservation?.desktopOrder[display] = [current, remote]
        var reads: [DisplayID] = []
        var labels: [String?] = ["External", "Office", nil]
        runtime.displayName = { id in
            reads.append(id)
            return labels.isEmpty ? nil : labels.removeFirst()
        }
        let source = try #require(f.model.observeWorkspace())
        let bundle = try #require(f.system.windows.first?.bundleIdentifier)
        let before = f.system.completeSweepCount
        let quick = runtime.switchingRows(source, loadMetadata: false)
        #expect(quick.rows.count == 3)
        #expect(reads.isEmpty)
        let picker = runtime.switchingRows(source)
        #expect(picker.rows.map(\.id) == quick.rows.map(\.id))
        #expect(reads == [display])
        #expect(picker.rows.last?.workspaceLabel == "Desktop 2 · External ↗")
        #expect(picker.rows.last?.destination == WindowDestination(desktop: "Desktop 2", display: "External"))
        #expect(picker.rows.last?.matches("External") == true)
        #expect(picker.rows.first?.destination == nil)
        let hover = runtime.switchingRows(source, app: bundle)
        #expect(hover.drawer.map(\.id) == picker.rows.map(\.id))
        #expect(hover.drawer.last?.workspace == "Desktop 2 · Office ↗")
        #expect(hover.drawer.last?.destination == WindowDestination(desktop: "Desktop 2", display: "Office"))
        #expect(reads == [display, display])
        let missing = runtime.switchingRows(source)
        #expect(missing.rows.last?.workspaceLabel == "Desktop 2 ↗")
        #expect(missing.rows.last?.destination == WindowDestination(desktop: "Desktop 2", display: nil))
        #expect(reads == [display, display, display])
        runtime.setIncludeOtherDesktops(false)
        #expect(runtime.switchingRows(source).rows.map(\.id) == [f.system.windows[0].id])
        #expect(runtime.switchingRows(source, app: bundle).drawer.count == 1)
        let restarted = WorkspaceRuntime(model: f.model, defaults: defaults)
        #expect(restarted.switchingRows(source).rows.count == 1)
        #expect(reads == [display, display, display])
        #expect(f.system.completeSweepCount == before)
        #expect(f.system.raiseRequests.isEmpty)
    }

}
