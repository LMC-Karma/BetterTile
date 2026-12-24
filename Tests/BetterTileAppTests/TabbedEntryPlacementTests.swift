import Foundation
import BetterTileCore
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .serialized)
struct TabbedEntryPlacementTests {
    private func configure(_ placement: String, preset: TabbedPreset, model: BetterTileModel) throws {
        // Decode the new key so this regression also runs against older builds.
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(model.configuration)) as? [String: Any])
        json["tabbedEntryPlacement"] = placement
        model.configuration = try ConfigurationStore.decode(JSONSerialization.data(withJSONObject: json))
        model.configuration.defaultTabbedPreset = preset
    }

    private func makeSystem(count: Int = 3) -> FakeAppWindowSystem {
        let system = makeManualWindowSystem()
        let first = system.windows[0]
        for index in 1..<count {
            var window = first
            window.id = WindowID(rawValue: "entry-\(index)")
            window.processIdentifier = Int32(900_000 + index)
            system.windows.append(window)
        }
        return system
    }

    private func settle(_ model: BetterTileModel, system: FakeAppWindowSystem) async throws {
        try #require(await system.waitFor {
            !model.hasPendingTabbedPlacement && model.windowEventTask == nil && model.settlementTasks.isEmpty
        })
    }

    @Test(arguments: ["allInOnePane", "onePerPane", "keepAdaptivePanes"], [TabbedPreset.single, .columns])
    func adaptiveEntryUsesPlacement(placement: String, preset: TabbedPreset) async throws {
        let system = makeSystem()
        let model = makeModel(system: system)
        defer { model.shutdown() }
        try configure(placement, preset: preset, model: model)
        model.setActiveMode(.bento)
        try await settle(model, system: system)
        let session = try #require(model.savedLayoutSessions()[system.mainDisplay.id])
        guard case let .bento(adaptive) = session else { Issue.record("Expected Adaptive session"); return }
        let writes = system.frameWriteCounts
        model.setActiveMode(.tabbed)
        try await settle(model, system: system)
        let state = try #require(model.activeTabbedState)
        if placement == "keepAdaptivePanes" {
            #expect(state.panes.count == 3)
            #expect(state.panes.allSatisfy { $0.tabs.count == 1 })
            #expect(state.layout.root == adaptive.root)
        } else {
            #expect(state.panes.count == preset.paneCount)
            let counts = state.panes.map { $0.tabs.count }
            #expect(counts == (placement == "onePerPane" && preset == .columns ? [2, 1] : [3] + Array(repeating: 0, count: preset.paneCount - 1)))
        }
        #expect(state.windowIDs == Set(system.windows.map(\.id)))
        // Every fixture accepts the requested frame immediately: one entry pass.
        for window in system.windows {
            #expect(system.frameWriteCounts[window.id, default: 0] - writes[window.id, default: 0] == 1)
        }
        let frames = system.windows.map(\.frame)
        let afterWrites = system.frameWriteCounts
        model.performTabbed(.undo)
        await system.advance(by: .seconds(1))
        try await settle(model, system: system)
        #expect(model.activeTabbedState == state)
        #expect(system.windows.map(\.frame) == frames)
        #expect(system.frameWriteCounts == afterWrites)
    }

    @Test(arguments: ["allInOnePane", "onePerPane", "keepAdaptivePanes"], [TabbedPreset.single, .columns])
    func firstManualEntryUsesPlacement(placement: String, preset: TabbedPreset) async throws {
        let system = makeSystem()
        let model = makeModel(system: system)
        defer { model.shutdown() }
        try configure(placement, preset: preset, model: model)
        model.setActiveMode(.manual)
        model.setActiveMode(.tabbed)
        try await settle(model, system: system)
        let state = try #require(model.activeTabbedState)
        #expect(state.panes.count == preset.paneCount)
        #expect(state.panes.map { $0.tabs.count } == (placement == "onePerPane" && preset == .columns ? [2, 1] : [3] + Array(repeating: 0, count: preset.paneCount - 1)))
    }

    @Test(arguments: ["allInOnePane", "onePerPane", "keepAdaptivePanes"])
    func manualReturnRestoresGroups(placement: String) async throws {
        let system = makeSystem()
        let model = makeModel(system: system)
        defer { model.shutdown() }
        model.setActiveMode(.manual)
        model.setActiveMode(.tabbed)
        try await settle(model, system: system)
        model.performTabbed(.preset(.rows, grouping: .distributeWindows))
        try await settle(model, system: system)
        let state = try #require(model.activeTabbedState)
        model.setActiveMode(.manual)
        try await settle(model, system: system)
        try #require(await system.waitFor { model.activeLayoutMode == .manual })
        try configure(placement, preset: .columns, model: model)
        model.setActiveMode(.tabbed)
        try await settle(model, system: system)
        #expect(model.activeTabbedState == state)
    }

    @Test(arguments: ["allInOnePane", "onePerPane", "keepAdaptivePanes"])
    func adaptiveAutomaticFloatEntryRegressionGuard(placement: String) async throws {
        let system = makeSystem(count: 7)
        let model = makeModel(system: system)
        defer { model.shutdown() }
        try configure(placement, preset: .columns, model: model)
        model.setActiveMode(.bento)
        try await settle(model, system: system)
        let session = try #require(model.savedLayoutSessions()[system.mainDisplay.id])
        guard case let .bento(adaptive) = session else { Issue.record("Expected Adaptive session"); return }
        #expect(!adaptive.floatingWindowIDs.isEmpty)
        model.setActiveMode(.tabbed)
        try await settle(model, system: system)
        let state = try #require(model.activeTabbedState)
        #expect(state.windowIDs == Set(system.windows.map(\.id)))
        #expect(state.automaticallyFloatingWindowIDs.isEmpty)
    }

    @Test(arguments: ["allInOnePane", "onePerPane", "keepAdaptivePanes"])
    func adaptiveEntryReplacesAnEarlierTabbedVisit(placement: String) async throws {
        let system = makeSystem()
        let model = makeModel(system: system)
        defer { model.shutdown() }
        model.configuration.defaultTabbedPreset = .rows
        model.setActiveMode(.tabbed)
        try await settle(model, system: system)
        let oldPaneIDs = try #require(model.activeTabbedState).panes.map(\.id)
        model.setActiveMode(.bento)
        try #require(await system.waitFor { model.activeLayoutMode == .bento })
        try await settle(model, system: system)
        try configure(placement, preset: .single, model: model)
        let target = try #require(model.captureLayoutWheelTarget())
        model.performLayoutWheel(.setMode(.tabbed), for: target)
        try await settle(model, system: system)
        let state = try #require(model.activeTabbedState)
        #expect(state.panes.count == (placement == "keepAdaptivePanes" ? 3 : 1))
        #expect(state.panes.map(\.id) != oldPaneIDs)
    }

    @Test(arguments: ["allInOnePane", "onePerPane", "keepAdaptivePanes"], [false, true])
    func retainedFloatKeepsIncomingFocus(placement: String, automatic: Bool) async throws {
        for fromWheel in [false, true] {
            let system = makeSystem(count: automatic ? 7 : 3)
            let floated = system.windows[automatic ? 6 : 1].id
            if automatic {
                let size = BTSize(width: 1200, height: 900)
                system.windows[6].constraints.minimumSize = size
                system.windows[6].constraints.minimumSizeSource = .probe
                system.windows[6].frame.size = size
                system.enforcedMinimumWidths[floated] = size.width
                system.enforcedMinimumHeights[floated] = size.height
            }
            let model = makeModel(system: system)
            defer { model.shutdown() }
            model.tabbedAutomaticFloatRetryDelay = .seconds(60)
            if !automatic {
                model.setActiveMode(.tabbed)
                try await settle(model, system: system)
                model.performTabbed(.float(floated))
                try await settle(model, system: system)
            }
            model.setActiveMode(.bento)
            try #require(await system.waitFor { model.activeLayoutMode == .bento })
            try await settle(model, system: system)
            guard case let .bento(adaptive) = model.savedLayoutSessions()[system.mainDisplay.id] else {
                Issue.record("Expected Adaptive before entry"); return
            }
            try #require(adaptive.floatingWindowIDs.contains(floated))
            system.focusedID = floated
            let frame = try #require(system.windows.first { $0.id == floated }).frame
            let raises = system.raiseRequests.count
            let writes = system.frameWriteCounts[floated, default: 0]
            try configure(placement, preset: .columns, model: model)
            if fromWheel {
                model.performLayoutWheel(.setMode(.tabbed), for: try #require(model.captureLayoutWheelTarget()))
            } else {
                model.setActiveMode(.tabbed)
            }
            try await settle(model, system: system)
            let state = try #require(model.activeTabbedState)
            #expect(state.floatingWindowIDs.contains(floated))
            #expect(state.automaticallyFloatingWindowIDs.contains(floated) == automatic)
            #expect(!state.windowIDs.contains(floated))
            #expect(try system.focusedWindow()?.id == floated)
            #expect(system.windows.first { $0.id == floated }?.frame == frame)
            #expect(system.frameWriteCounts[floated, default: 0] == writes)
            let entryRaises = system.raiseRequests.dropFirst(raises)
            #expect(!entryRaises.contains { $0.0 != floated && $0.1 })
        }
    }

    /// Live check: Adaptive shows a full-height left window and a right
    /// column of two on a 2560 x 1440 screen. With One per pane, Grid must put
    /// the bottom-right window in the bottom-right pane and leave bottom-left
    /// empty. Columns must make it a tab of the right pane, which it lies in.
    /// Both in one placement, with the focused window selected.
    @Test(arguments: [TabbedPreset.grid, .columns])
    func entryFromAdaptiveKeepsEachWindowInThePaneItCovers(preset: TabbedPreset) async throws {
        let system = makeSystem(count: 3)
        let id = system.mainDisplay.id
        let area = BTRect(x: 0, y: 30, width: 2560, height: 1410)
        system.availableDisplays = [DisplaySnapshot(id: id, frame: BTRect(x: 0, y: 0, width: 2560, height: 1440),
                                                    visibleFrame: area, isMain: true)]
        let a = system.windows[0].id, b = system.windows[1].id, c = system.windows[2].id
        system.windows[0].frame = BTRect(x: 1281, y: 736, width: 1279, height: 704)
        system.windows[1].frame = BTRect(x: 1281, y: 30, width: 1279, height: 705)
        system.windows[2].frame = BTRect(x: 0, y: 30, width: 1280, height: 1410)
        system.focusedID = a
        let model = makeModel(system: system)
        defer { model.shutdown() }
        try configure("onePerPane", preset: preset, model: model)
        model.setActiveMode(.bento)
        try await settle(model, system: system)
        var tree = BentoLayoutState(root: .partition(BentoPartition(axis: .vertical, weight: 0.5,
            first: .leaf(c), second: .partition(BentoPartition(axis: .horizontal, weight: 0.5,
                first: .leaf(b), second: .leaf(a))))))
        // The model's own pane gap, so Adaptive does not rewrite these frames.
        tree.metrics.paneGap = model.configuration.bentoInnerGap
        let old = Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, $0.frame) })
        let display = try #require(system.displays().first)
        let placed = Dictionary(uniqueKeysWithValues: BentoLayoutEngine(state: tree)
            .placements(for: system.windows, in: display).map { ($0.windowID, $0.frame) })
        for index in system.windows.indices { system.windows[index].frame = try #require(placed[system.windows[index].id]) }
        model.dividerResize.bentoStateChangedHandler?(id, tree, placed, old)
        try await settle(model, system: system)
        // The Adaptive frames from the live check.
        try #require(system.windows[0].frame == BTRect(x: 1281, y: 736, width: 1279, height: 704), "A \(system.windows[0].frame)")
        try #require(system.windows[1].frame == BTRect(x: 1281, y: 30, width: 1279, height: 705), "B \(system.windows[1].frame)")
        try #require(system.windows[2].frame == BTRect(x: 0, y: 30, width: 1280, height: 1410), "C \(system.windows[2].frame)")
        let writes = system.frameWriteCounts
        model.setActiveMode(.tabbed)
        try await settle(model, system: system)
        let state = try #require(model.activeTabbedState)
        let frames = state.frames(in: area)
        let panes = state.panes.sorted {
            let p = frames[$0.id]!, q = frames[$1.id]!
            return p.minY == q.minY ? p.minX < q.minX : p.minY < q.minY
        }
        #expect(panes.map(\.tabs) == (preset == .grid ? [[c], [b], [], [a]] : [[c], [b, a]]))
        #expect(state.selectedWindowIDs.contains(c))
        #expect(state.activeWindowID == a)
        #expect(try system.focusedWindow()?.id == a)
        for window in system.windows {
            #expect(system.frameWriteCounts[window.id, default: 0] - writes[window.id, default: 0] == 1)
        }
        // One placement: a single Undo returns to Adaptive's layout.
        model.performTabbed(.undo)
        await system.advance(by: .seconds(1))
        try await settle(model, system: system)
        #expect(model.activeTabbedState == state)
    }

    /// Manual entry with fewer windows than panes: the window takes the pane
    /// it lies in, and the other panes stay empty.
    @Test
    func manualEntryWithFewerWindowsKeepsTheWindowInItsPane() async throws {
        let system = makeSystem(count: 2)
        system.windows[0].frame = BTRect(x: 700, y: 500, width: 200, height: 200)
        system.windows[1].frame = BTRect(x: 560, y: 60, width: 300, height: 200)
        let bottomRight = system.windows[0].id, topRight = system.windows[1].id
        system.focusedID = bottomRight
        let model = makeModel(system: system)
        defer { model.shutdown() }
        try configure("onePerPane", preset: .grid, model: model)
        model.setActiveMode(.manual)
        try await settle(model, system: system)
        let writes = system.frameWriteCounts
        model.setActiveMode(.tabbed)
        try await settle(model, system: system)
        let state = try #require(model.activeTabbedState)
        let frames = state.frames(in: system.mainDisplay.visibleFrame)
        let panes = state.panes.sorted {
            let p = frames[$0.id]!, q = frames[$1.id]!
            return p.minY == q.minY ? p.minX < q.minX : p.minY < q.minY
        }
        #expect(panes.map(\.tabs) == [[], [topRight], [], [bottomRight]])
        #expect(state.activeWindowID == bottomRight)
        #expect(try system.focusedWindow()?.id == bottomRight)
        for window in system.windows {
            #expect(system.frameWriteCounts[window.id, default: 0] - writes[window.id, default: 0] == 1)
        }
    }
}
