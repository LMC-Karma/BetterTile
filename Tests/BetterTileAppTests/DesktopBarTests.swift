// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication) struct DesktopBarTests {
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

    @Test func growingFullDockDismissesAnOverlappingPreviewWithoutAnotherWindowSweep() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        var panel: NSPanel?
        let panels = WorkspacePanels(present: { panel = $0; return false }, switcherArea: { _ in nil },
                                     observeClicks: { _ in {} })
        let runtime = WorkspaceRuntime(model: f.model, panels: panels)
        let main = NSRect(x: 0, y: 0, width: 1000, height: 800)
        let dock = BTRect(x: 1008, y: 740, width: 984, height: 60)
        let area = try #require(DockPreviewArea(dock: dock, display: f.other))
        #expect(runtime.placeDesktopBar(dock: dock, main: main, refresh: true))
        #expect(panel == nil)
        runtime.showAppPreview("com.example.Test", in: area, anchor: dock.center, main: main)
        let preview = try #require(panel)
        let sweeps = f.system.completeSweepCount
        #expect(preview.contentView != nil)
        #expect(runtime.placeDesktopBar(dock: dock, main: main, refresh: false))
        #expect(preview.contentView != nil)
        let enlarged = BTRect(x: 1008, y: 688, width: 984, height: 112)
        #expect(runtime.placeDesktopBar(dock: enlarged, main: main, refresh: false))
        #expect(preview.contentView == nil)
        #expect(f.system.completeSweepCount == sweeps)
    }

    @Test func drawerListsNumberedDesktopsWithoutSetupAndNamesReplaceNumbers() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let display = f.other.id
        let here = NativeSpaceID(rawValue: 2), remote = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation?.knownSpacesByDisplay[display] = [here, remote]
        f.system.desktopObservation?.desktopOrder[display] = [remote, here]
        let observation = try #require(f.system.desktopObservation)
        let runtime = WorkspaceRuntime(model: f.model)
        let reads = f.system.completeSweepCount
        let initial = runtime.workspaceActions(on: display, observation: observation)
        #expect(initial.map(\.title) == ["Desktop 1 ↗", "Desktop 2 ✓"])
        #expect(runtime.bindings.catalog.entries.isEmpty)
        #expect(runtime.workspaceActions(on: display, observation: nil).isEmpty)
        let desktop = SavedLayoutDesktop(displayID: display, spaceID: here)
        let writing = runtime.bindings.assign(name: "Writing", to: desktop, observation: observation)
        _ = try #require(writing)
        let named = runtime.workspaceActions(on: display, observation: observation)
        #expect(named.map(\.title) == ["Desktop 1 ↗", "Writing ✓"])
        #expect(Set(named.map(\.id)).count == 2)
        named.last?.perform()
        f.system.desktopObservation?.desktopOrder[display] = [here, remote]
        initial.first?.perform()
        #expect(runtime.bindings.catalog.entries.count == 1)
        #expect(f.system.completeSweepCount == reads)
        #expect(f.system.raiseRequests.isEmpty && f.system.applicationActivations.isEmpty)
        #expect(f.system.frameWriteCounts.isEmpty && f.model.savedLayoutApplier?.lastRun == nil)
    }

    @Test func barUsesTheDockDisplayWithoutAnInventoryReadAndRejectsStaleClicks() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let secondary = f.other.id
        let here = NativeSpaceID(rawValue: 2), remote = NativeSpaceID(rawValue: 3)
        f.system.desktopObservation?.knownSpacesByDisplay[secondary] = [here, remote]
        f.system.desktopObservation?.desktopOrder[secondary] = [here, remote]
        let runtime = WorkspaceRuntime(model: f.model)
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

    @Test func quickTapAndFilteredRowsDoNotLoadUnusedIcons() throws {
        let f = try SavedLayoutActionFixture()
        defer { f.close() }
        let remote = NativeSpaceID(rawValue: 3)
        var hidden = f.system.windows[0]
        hidden.id = .init(rawValue: "44:1:2")
        hidden.processIdentifier = 44
        f.system.windows.append(hidden)
        f.system.desktopObservation?.knownSpacesByDisplay[f.other.id] = [.init(rawValue: 2), remote]
        f.system.desktopObservation?.windowMembership[hidden.id] = [remote]
        let source = try #require(f.model.observeWorkspace())
        var loaded: [Int32] = []
        let rows = WorkspaceRows(source, bindings: .init(), loadMetadata: false) { loaded.append($0); return ("Test", nil) }
        #expect(rows.rows.count == 2)
        #expect(loaded.isEmpty)
        let local = WorkspaceRows(source, bindings: .init(), localOnly: true) { loaded.append($0); return ("Test", nil) }
        #expect(local.rows.map(\.id) == [f.system.windows[0].id])
        #expect(loaded == [f.system.windows[0].processIdentifier])
    }
}
