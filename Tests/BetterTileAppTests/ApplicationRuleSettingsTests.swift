import AppKit
import BetterTileCore
import BetterTileMacOS
import Foundation
import Testing
@testable import BetterTileApp

@Test(.appTestApplication) @MainActor func appRuleAddChangeAndRemovePersistWithoutAccessibility() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = ConfigurationStore(fileURL: directory.appending(path: "configuration.json"))
    let system = FakeAppWindowSystem()
    system.permission = false
    let model = makeOffscreenModel(store: store, system: system, startRuntime: false)
    defer { model.shutdown() }
    let id = "test.uninstalled.application"
    #expect(!model.hasAccessibilityPermission)
    model.setRule(.excludeFromBento, for: id)
    model.flushConfiguration()
    #expect(try store.load().applicationRules.rule(for: id) == .excludeFromBento)
    model.setRule(.ignoreEverywhere, for: id)
    model.flushConfiguration()
    #expect(try store.load().applicationRules.entries.count == 1)
    #expect(try store.load().applicationRules.rule(for: id) == .ignoreEverywhere)
    model.setRule(.manageNormally, for: id)
    model.flushConfiguration()
    #expect(try store.load().applicationRules.isEmpty)
    model.setRule(.excludeFromBento, for: id)
    model.clearRule(for: id)
    model.flushConfiguration()
    #expect(try store.load().applicationRules.isEmpty)
    #expect(system.completeSweepCount == 0)
    #expect(system.frameWriteCounts.isEmpty)
}

@MainActor @Suite(.appTestApplication, .serialized) struct ApplicationRuleModelTests {
    enum SheetResult: CaseIterable {
        case existingRule, newRule, replacement
    }

    @Test func disabledRuleAllowsPlacementAndKeepsBundleMatches() {
        let system = FakeAppWindowSystem()
        var other = system.windows[0]
        other.id = WindowID(rawValue: "other-app")
        other.bundleIdentifier = "test.other"
        system.windows.append(other)
        let model = makeModel(system: system)
        defer { model.shutdown() }
        let id = "com.example.Test"
        let window = system.windows[0]
        model.watchdog()
        model.setRule(.ignoreEverywhere, for: id)
        let target = LayoutWheelTarget(windowID: window.id, displayID: window.displayID,
                                       visibleFrame: system.mainDisplay.visibleFrame)
        guard case .unavailable = model.previewLayoutWheel(.windowAction(.leftHalf), for: target) else {
            Issue.record("An enabled Ignore Everywhere rule must reject placement")
            return
        }
        model.setRuleEnabled(false, for: id)
        #expect(model.configuration.applicationRules.rule(for: id) == .manageNormally)
        guard case let .ready(placements) = model.previewLayoutWheel(.windowAction(.leftHalf), for: target) else {
            Issue.record("A disabled rule must allow normal placement")
            return
        }
        #expect(placements.map(\.windowID) == [window.id])
        #expect(model.matchingRuleWindows(for: id).map(\.id) == [window.id])
        #expect(model.matchingRuleWindows(for: "test.other").map(\.id) == [other.id])
        model.setRuleEnabled(true, for: id)
        guard case .unavailable = model.previewLayoutWheel(.windowAction(.leftHalf), for: target) else {
            Issue.record("Enabling the rule again must reject placement")
            return
        }
    }

    @Test(arguments: [false, true])
    func movingRuleKeepsParticipationAndEnabledState(enabled: Bool) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigurationStore(fileURL: directory.appending(path: "configuration.json"))
        let system = FakeAppWindowSystem()
        system.permission = false
        let model = makeOffscreenModel(store: store, system: system, startRuntime: false)
        defer { model.shutdown() }
        model.setRule(.excludeFromBento, for: "test.original")
        model.setRuleEnabled(enabled, for: "test.original")
        model.moveRule(from: "test.original", to: "test.replacement")
        model.flushConfiguration()
        let moved = try store.load().applicationRules
        #expect(moved.configuredRule(for: "test.original") == nil)
        #expect(moved.configuredRule(for: "test.replacement") == .excludeFromBento)
        #expect(moved.isEnabled(for: "test.replacement") == enabled)
        #expect(moved.entries.count == 1)

        model.setRule(.ignoreEverywhere, for: "test.occupied")
        model.setRuleEnabled(false, for: "test.occupied")
        let before = model.configuration
        model.moveRule(from: "test.replacement", to: "test.occupied")
        #expect(model.configuration == before, "Even a disabled target rule must be preserved")
        model.flushConfiguration()
        #expect(try store.load() == before)
    }

    @Test func configurationBeforeEnabledSwitchPreservesExistingFields() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigurationStore(fileURL: directory.appending(path: "configuration.json"))
        // Captured using ConfigurationStore.save at schema version 12, before rules had an Enabled
        // switch, with empty shortcuts and two app rules. Keep this literal independent of today's encoder.
        let original = Data(#"{"accessibilityPromptRequested":false,"adjacencyTolerance":6,"applicationRules":[{"bundleIdentifier":"test.ignored","rule":"ignoreEverywhere"},{"bundleIdentifier":"test.missing","rule":"excludeFromBento"}],"bentoBalancesNewWindows":false,"bentoInnerGap":1,"bentoNewWindowSide":"automatic","bentoSwapHoverDelay":0.12,"defaultLayoutMode":"manual","defaultTabbedPreset":"single","dividerThickness":8,"dividerVisibility":"hoverAndDrag","doubleClickTitleBarToMaximize":true,"enhancedUserInterfacePolicy":"disableAndRestore","keyboardShortcutsEnabled":true,"layoutWheel":{"innerSlots":[{"windowAction":{"_0":"topHalf"}},{"windowAction":{"_0":"topRightQuarter"}},{"windowAction":{"_0":"rightHalf"}},{"windowAction":{"_0":"bottomRightQuarter"}},{"windowAction":{"_0":"bottomHalf"}},{"windowAction":{"_0":"bottomLeftQuarter"}},{"windowAction":{"_0":"leftHalf"}},{"windowAction":{"_0":"topLeftQuarter"}}],"isEnabled":true,"keyboardModifiers":14,"keyboardTriggerEnabled":true,"levelCount":1,"middleClickTriggerEnabled":false,"outerSlots":[{"windowAction":{"_0":"maximize"}},{"windowAction":{"_0":"almostMaximize"}},{"windowAction":{"_0":"nextDisplay"}},{"windowAction":{"_0":"centerResize"}},{"windowAction":{"_0":"restore"}},{"windowAction":{"_0":"center"}},{"windowAction":{"_0":"previousDisplay"}},{"repairBento":{}}],"scale":1},"leavesSpaceForDock":false,"linkedResizeEnabled":true,"macOSTilingRecommendationAcknowledged":false,"menuBarActions":["leftHalf","rightHalf","topHalf","bottomHalf","leftThird","centerThird","rightThird","leftTwoThirds","rightTwoThirds","topLeftQuarter","topRightQuarter","bottomLeftQuarter","bottomRightQuarter","topLeftSixth","topCenterSixth","topRightSixth","bottomLeftSixth","bottomCenterSixth","bottomRightSixth","maximize","almostMaximize","center","centerResize","moveLeft","moveRight","moveUp","moveDown","growWidth","shrinkWidth","growHeight","shrinkHeight","previousDisplay","nextDisplay","restore","showTabBar"],"overlayAppearance":{"strength":0.5,"useLiquidGlass":true},"resizeFeedbackMode":"ghost","schemaVersion":12,"setupCompletionVersion":0,"shortcuts":[],"showDockIcon":false,"showMenuBarIcon":true,"singleWindowPlacement":"maximize","snapAreaBindings":[{"action":"topLeftQuarter","area":"topLeft"},{"action":"almostMaximize","area":"top"},{"action":"topRightQuarter","area":"topRight"},{"action":"leftHalf","area":"left"},{"action":"rightHalf","area":"right"},{"action":"bottomLeftQuarter","area":"bottomLeft"},{"area":"bottom"},{"action":"bottomRightQuarter","area":"bottomRight"}],"snapCornerActivationSize":64,"snapEdgeActivationDistance":5,"snapSuppressionModifiers":2,"snappingEnabled":true,"stageManagerRecommendationAcknowledged":false,"tabbedRestoresPaneSizes":true,"tabbedStripPresentation":"alwaysVisible"}"#.utf8)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try original.write(to: store.fileURL)
        let model = makeOffscreenModel(store: store, system: FakeAppWindowSystem(), startRuntime: false)
        defer { model.shutdown() }
        #expect(model.configurationLoadError == nil)
        #expect(model.configuration.layoutWheel.style == .custom)
        #expect(model.configuration.applicationRules.entries.allSatisfy { $0.isEnabled })
        #expect(model.configuration.applicationRules.entries.map(\.bundleIdentifier) == ["test.ignored", "test.missing"])
        #expect(model.configuration.applicationRules.configuredRule(for: "test.ignored") == .ignoreEverywhere)
        #expect(model.configuration.applicationRules.configuredRule(for: "test.missing") == .excludeFromBento)
        let loaded = model.configuration
        // Make the model dirty through its injected visibility callback, then restore
        // the preference. The Dock preference changes the real app activation policy.
        model.updateConfiguration { $0.showMenuBarIcon.toggle() }
        model.updateConfiguration { $0.showMenuBarIcon.toggle() }
        #expect(model.configuration == loaded)
        // Recreating the file proves flushConfiguration really writes instead of doing nothing.
        try FileManager.default.removeItem(at: store.fileURL)
        model.flushConfiguration()
        // Additive wheel fields may be written without changing the schema or any
        // field understood by the older build, including its enabled app rules.
        var saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any])
        var wheel = try #require(saved["layoutWheel"] as? [String: Any])
        for field in ["appearance", "groupOverrides", "groupedInnerSlots", "slotDefaults", "triggers"] {
            #expect(wheel.removeValue(forKey: field) != nil)
        }
        saved["layoutWheel"] = wheel
        // An additive top-level field is also written with its default, without a
        // schema change: the older build ignores it.
        #expect(saved.removeValue(forKey: "keepsDesktopLayoutsAcrossDisplays") as? Bool == true)
        #expect(saved.removeValue(forKey: "showsOverlaysInScreenRecordings") as? Bool == false)
        #expect(saved.removeValue(forKey: "resultPills") as? String == "problemsOnly")
        #expect(saved.removeValue(forKey: "focusHalo") as? String == "afterActions")
        #expect((saved.removeValue(forKey: "focusEffects") as? [String: Any])?["border"] as? String == "off")
        #expect(saved.removeValue(forKey: "showRepairMenuBarItem") as? Bool == true)
        #expect(saved.removeValue(forKey: "tabbedEntryPlacement") as? String == "allInOnePane")
        #expect(saved.removeValue(forKey: "windowMotion") as? String == "instant")
        // The one documented change: an untouched One Level wheel's bottom slot
        // moves from Bottom Half to Repair Layout once.
        var expected = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var expectedWheel = try #require(expected["layoutWheel"] as? [String: Any])
        var expectedSlots = try #require(expectedWheel["innerSlots"] as? [Any])
        expectedSlots[LayoutWheelSector.bottom.rawValue] = ["repairBento": [String: Any]()]
        expectedWheel["innerSlots"] = expectedSlots
        expected["layoutWheel"] = expectedWheel
        #expect(NSDictionary(dictionary: saved) == NSDictionary(dictionary: expected))
        #expect(try store.load() == loaded)
    }
}

