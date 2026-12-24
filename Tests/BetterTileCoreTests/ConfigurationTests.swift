import Foundation
import Testing
@testable import BetterTileCore

@Test func configurationAtomicRoundTrip() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = ConfigurationStore(fileURL: directory.appending(path: "configuration.json"))
    var configuration = BetterTileConfiguration()
    configuration.showDockIcon = true
    configuration.setupCompletionVersion = 1
    configuration.macOSTilingRecommendationAcknowledged = true
    configuration.stageManagerRecommendationAcknowledged = true
    configuration.singleWindowPlacement = .almostMaximize
    try store.save(configuration)
    #expect(try store.load() == configuration)
    #expect(!(try Data(contentsOf: store.fileURL)).contains(0x0A))
    configuration.showDockIcon = false
    configuration.singleWindowPlacement = .center
    try store.save(configuration)
    #expect(try store.load() == configuration)
    #expect(!(try Data(contentsOf: store.fileURL)).contains(0x0A))
}

@Test func menuBarActionsUseTheNativeDefaultOrderAndPreserveAnEmptyChoice() throws {
    let defaults = BetterTileConfiguration()
    #expect(defaults.menuBarActions == WindowAction.menuBarDefaultOrder)
    #expect(defaults.menuBarActions.count == 35)

    var customized = defaults
    customized.menuBarActions = [.rightHalf, .rightHalf, .leftHalf]
    let decoded = try ConfigurationStore.decode(JSONEncoder().encode(customized))
    #expect(decoded.menuBarActions == [.rightHalf, .leftHalf])

    customized.menuBarActions = []
    let empty = try ConfigurationStore.decode(JSONEncoder().encode(customized))
    #expect(empty.menuBarActions.isEmpty)

    let unknown = try ConfigurationStore.decode(JSONSerialization.data(withJSONObject: [
        "schemaVersion": BetterTileConfiguration.currentSchemaVersion,
        "menuBarActions": ["rightHalf", "futureAction", "rightHalf", "leftHalf"],
    ]))
    #expect(unknown.menuBarActions == [.rightHalf, .leftHalf])
}

@Test func configurationMutationsSelectOnlyTheirRuntimeDomains() {
    let original = BetterTileConfiguration()
    let mutations: [(ConfigurationChangeSet, (inout BetterTileConfiguration) -> Void)] = [
        ([.activationPolicy], { $0.showDockIcon.toggle() }),
        ([.snapping], { $0.snappingEnabled.toggle() }),
        ([.linkedResize], { $0.linkedResizeEnabled.toggle() }),
        ([.bentoGeometry], { $0.defaultLayoutMode = .bento }),
        ([.bentoGeometry], { $0.singleWindowPlacement = .almostMaximize }),
        ([.divider], { $0.resizeFeedbackMode = .live }),
        ([.divider], { $0.dividerVisibility = .dragOnly }),
        ([.divider], { $0.dividerThickness = 10 }),
        ([.overlayAppearance], { $0.overlayAppearance.useLiquidGlass = false }),
        ([.overlayAppearance], { $0.overlayAppearance.strength = 0.8 }),
        ([.bentoGeometry], { $0.bentoInnerGap = 4 }),
        ([.bentoGeometry], { $0.bentoSwapHoverDelay = 0.3 }),
        ([.snapping], { $0.snapSuppressionModifiers = .command }),
        ([.linkedResize, .divider, .bentoGeometry], { $0.adjacencyTolerance = 8 }),
        ([.snapping], { $0.snapAreaBindings[0].action = nil }),
        ([.snapping], { $0.snapEdgeActivationDistance = 40 }),
        ([.snapping], { $0.snapCornerActivationSize = 160 }),
        ([.titleBar], { $0.doubleClickTitleBarToMaximize.toggle() }),
        ([.shortcuts], { $0.shortcuts[0].shortcut = nil }),
        ([.shortcuts], { $0.keyboardShortcutsEnabled = false }),
        ([.applicationRules], { $0.applicationRules.set(.ignoreEverywhere, for: "test.application") }),
        ([.accessibilityWrites], { $0.enhancedUserInterfacePolicy = .disableOnly }),
        ([], { $0.defaultTabbedPreset = .columns }),
        ([], { $0.tabbedEntryPlacement = .onePerPane }),
        ([], { $0.bentoNewWindowSide = .left }),
        ([], { $0.setupCompletionVersion = 1 }),
        ([], { $0.macOSTilingRecommendationAcknowledged = true }),
        ([], { $0.stageManagerRecommendationAcknowledged = true }),
        ([.layoutWheel], { $0.layoutWheel.levelCount = .two }),
        ([.menuBarIcon], { $0.showMenuBarIcon.toggle() }),
        ([.menuBarIcon], { $0.showRepairMenuBarItem.toggle() }),
        ([.resultPills], { $0.resultPills = .problemsOnly }),
        ([.focusHalo], { $0.focusHalo = .everyFocusChange }),
        ([.focusHalo], { $0.focusEffects.border = .thick }),
        ([], { $0.accessibilityPromptRequested = true }),
    ]

    for (expected, mutation) in mutations {
        var changed = original
        mutation(&changed)
        #expect(ConfigurationChangeSet.between(original, changed) == expected)
    }

    #expect(ConfigurationChangeSet.between(original, original).isEmpty)

    var menuOnly = original
    menuOnly.menuBarActions = [.rightHalf, .leftHalf]
    #expect(ConfigurationChangeSet.between(original, menuOnly).isEmpty)
}

@Test func layoutWheelConfigurationNormalizesUnsafeValues() throws {
    var configuration = BetterTileConfiguration()
    configuration.layoutWheel.innerSlots = [.repairBento]
    configuration.layoutWheel.outerSlots = []
    configuration.layoutWheel.keyboardModifiers = ShortcutModifiers(
        rawValue: ShortcutModifiers.control.rawValue | (1 << 20)
    )

    let normalized = try configuration.validated().layoutWheel
    #expect(normalized.innerSlots == LayoutWheelConfiguration.oneLevelDefaultInnerSlots)
    #expect(normalized.outerSlots == LayoutWheelConfiguration.defaultOuterSlots)
    #expect(normalized.keyboardModifiers == [.control, .option, .shift])
}

@Test func schemaNineWidensTheSingleWindowPlacementToTheActionList() throws {
    // The three cases stored by schemas 5 to 8 map onto the wider list.
    let almost = try ConfigurationStore.decode(JSONSerialization.data(withJSONObject: [
        "schemaVersion": 8,
        "singleWindowInitialPlacement": "almostMaximize",
    ]))
    #expect(almost.schemaVersion == BetterTileConfiguration.currentSchemaVersion)
    #expect(almost.singleWindowPlacement == .almostMaximize)

    let unchanged = try ConfigurationStore.decode(JSONSerialization.data(withJSONObject: [
        "schemaVersion": 8,
        "singleWindowInitialPlacement": "unchanged",
    ]))
    #expect(unchanged.singleWindowPlacement == nil)

    let absent = try ConfigurationStore.decode(JSONSerialization.data(withJSONObject: [
        "schemaVersion": 8,
    ]))
    #expect(absent.singleWindowPlacement == .maximize)

    // The legacy key is read once and never written again.
    let object = try #require(
        JSONSerialization.jsonObject(with: try JSONEncoder().encode(almost)) as? [String: Any]
    )
    #expect(object["singleWindowInitialPlacement"] == nil)
    #expect(object["singleWindowPlacement"] as? String == "almostMaximize")
}

@Test func aRelativeActionIsNotAcceptedAsASingleWindowPlacement() throws {
    // Move, grow, shrink, display transfer and restore all describe a change to
    // an existing frame, so they cannot describe where a lone window belongs.
    for relative in WindowAction.allCases where !WindowAction.snapAssignableActions.contains(relative) {
        let decoded = try ConfigurationStore.decode(JSONSerialization.data(withJSONObject: [
            "schemaVersion": 9,
            "singleWindowPlacement": relative.rawValue,
        ]))
        #expect(decoded.singleWindowPlacement == .maximize)
    }

    var handEdited = BetterTileConfiguration()
    handEdited.singleWindowPlacement = .growWidth
    #expect(try handEdited.validated().singleWindowPlacement == .maximize)
}

@Test func versionOneConfigurationMigratesWithoutPersistingWindowIDs() throws {
    let legacy: [String: Any] = [
        "schemaVersion": 1,
        "showDockIcon": true,
        "layoutMode": "bento",
        "bentoEnabled": true,
        "bentoStates": ["main": ["floatingWindowIDs": []]],
    ]
    let migrated = try ConfigurationStore.decode(JSONSerialization.data(withJSONObject: legacy))
    #expect(migrated.schemaVersion == BetterTileConfiguration.currentSchemaVersion)
    #expect(migrated.showDockIcon)
    #expect(!migrated.linkedResizeEnabled)
    #expect(migrated.defaultLayoutMode == .bento)
    #expect(migrated.resizeFeedbackMode == .ghost)
    #expect(migrated.dividerVisibility == .hoverAndDrag)
    #expect(migrated.dividerThickness == 6)
    #expect(migrated.bentoSwapHoverDelay == 0.12)
    #expect(migrated.singleWindowPlacement == .maximize)
    #expect(migrated.snapAreaBindings.first(where: { $0.area == .top })?.action == .almostMaximize)
    #expect(migrated.doubleClickTitleBarToMaximize)

    let encoded = try JSONEncoder().encode(migrated)
    let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(object["layoutMode"] == nil)
    #expect(object["bentoEnabled"] == nil)
    #expect(object["bentoStates"] == nil)
}

@Test func versionTwoDefaultShortcutsMigrateToStandardDefaults() throws {
    let encodedBindings = try JSONEncoder().encode(BetterTileConfiguration.legacyDefaultShortcutsV2)
    let bindingsObject = try #require(JSONSerialization.jsonObject(with: encodedBindings) as? [[String: Any]])
    let data = try JSONSerialization.data(withJSONObject: [
        "schemaVersion": 2,
        "shortcuts": bindingsObject,
    ])

    let migrated = try ConfigurationStore.decode(data)
    #expect(migrated.shortcuts.first(where: { $0.action == .maximize })?.shortcut?.keyCode == 36)
    #expect(migrated.shortcuts.first(where: { $0.action == .topLeftQuarter })?.shortcut?.keyLabel == "U")
    #expect(migrated.shortcuts.first(where: { $0.action == .restore })?.shortcut?.keyCode == 51)
}

@Test func versionTwoCustomShortcutsArePreserved() throws {
    let custom = [ShortcutBinding(
        action: .maximize,
        shortcut: KeyboardShortcut(keyCode: 11, modifiers: [.control, .option], keyLabel: "B")
    )]
    let encodedBindings = try JSONEncoder().encode(custom)
    let bindingsObject = try #require(JSONSerialization.jsonObject(with: encodedBindings) as? [[String: Any]])
    let data = try JSONSerialization.data(withJSONObject: [
        "schemaVersion": 2,
        "shortcuts": bindingsObject,
    ])

    let migrated = try ConfigurationStore.decode(data)
    #expect(migrated.shortcuts == custom)
}

@Test func resizeInteractionConfigurationIsValidated() {
    var configuration = BetterTileConfiguration()
    configuration.dividerThickness = 20
    #expect(throws: ConfigurationError.invalidDividerThickness) { try configuration.validated() }
    configuration.dividerThickness = 6
    configuration.bentoSwapHoverDelay = 2
    #expect(throws: ConfigurationError.invalidBentoSwapHoverDelay) { try configuration.validated() }
    configuration.bentoSwapHoverDelay = 0.12
}

@Test func shortLivedVersionFourGestureDefaultsRollBackCleanly() throws {
    let configuration = try ConfigurationStore.decode(JSONSerialization.data(withJSONObject: [
        "schemaVersion": 4,
        "bentoInnerGap": 8,
        "bentoSwapHoverDelay": 0.25,
        "dockReservationMode": "always",
        "singleWindowInitialPlacement": "unchanged",
    ]))
    #expect(configuration.bentoSwapHoverDelay == 0.12)
    #expect(configuration.bentoInnerGap == 0)
    #expect(configuration.singleWindowPlacement == .maximize)
    #expect(!configuration.leavesSpaceForDock)
}

@Test func schemaSixAddsGapAndKeepsExistingResizeFeedbackChoice() throws {
    let existing = try ConfigurationStore.decode(JSONSerialization.data(withJSONObject: [
        "schemaVersion": 5,
        "resizeFeedbackMode": "ghost",
    ]))
    #expect(existing.resizeFeedbackMode == .ghost)
    #expect(existing.bentoInnerGap == 0)

    let versionSix = try ConfigurationStore.decode(JSONSerialization.data(withJSONObject: [
        "schemaVersion": 6,
        "bentoInnerGap": 9,
        "resizeFeedbackMode": "live",
    ]))
    #expect(versionSix.bentoInnerGap == 9)
    #expect(versionSix.resizeFeedbackMode == .live)
}

@Test func linkedModeMigratesToNativeAndKeepsResizeOption() throws {
    let data = try JSONSerialization.data(withJSONObject: [
        "schemaVersion": 2,
        "defaultLayoutMode": "linked",
        "linkedResizeEnabled": true,
    ])

    let configuration = try ConfigurationStore.decode(data)
    #expect(configuration.defaultLayoutMode == .manual)
    #expect(configuration.linkedResizeEnabled)
    #expect(LayoutMode.availableModes == [.manual, .bento, .tabbed])

    let roundTrip = try ConfigurationStore.decode(JSONEncoder().encode(configuration))
    #expect(roundTrip.linkedResizeEnabled)
}

@Test func tabbedModeRemainsAvailableAfterConfigurationRoundTrip() throws {
    let data = try JSONSerialization.data(withJSONObject: [
        "schemaVersion": BetterTileConfiguration.currentSchemaVersion,
        "defaultLayoutMode": "tabbed-v1",
    ])
    let configuration = try ConfigurationStore.decode(data)
    #expect(LayoutMode.availableModes.contains(.tabbed))
    #expect(LayoutMode.tabbed.title == "Tabbed")
    #expect(configuration.defaultLayoutMode == .tabbed)

    let roundTrip = try ConfigurationStore.decode(JSONEncoder().encode(configuration))
    #expect(roundTrip.defaultLayoutMode == .tabbed)
}

@Test func removedTabbedModeMigratesToBento() throws {
    let data = try JSONSerialization.data(withJSONObject: [
        "schemaVersion": 7,
        "defaultLayoutMode": "tabbed",
        "tabbedArrangement": "focus",
    ])

    let configuration = try ConfigurationStore.decode(data)
    #expect(configuration.defaultLayoutMode == .bento)
    let encoded = try #require(
        JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any]
    )
    #expect(encoded["tabbedArrangement"] == nil)
}

@Test func shortcutConflictIsRejected() {
    let shortcut = KeyboardShortcut(keyCode: 1, modifiers: [.control, .option], keyLabel: "S")
    var configuration = BetterTileConfiguration()
    configuration.shortcuts = [
        ShortcutBinding(action: .leftHalf, shortcut: shortcut),
        ShortcutBinding(action: .rightHalf, shortcut: shortcut),
    ]
    #expect(throws: ConfigurationError.shortcutConflict) { try configuration.validated() }
    #expect(ShortcutValidator.conflicts(in: configuration.shortcuts).first?.actions == [.leftHalf, .rightHalf])
}

@Test func invalidSnapActivationFileDoesNotSilentlyResetPreferences() throws {
    for (key, value) in [("snapEdgeActivationDistance", 41), ("snapCornerActivationSize", 15)] {
        #expect(throws: (any Error).self) {
            try ConfigurationStore.decode(JSONSerialization.data(withJSONObject: [key: value, "showDockIcon": true, "schemaVersion": 12]))
        }
    }
    #expect(throws: ConfigurationError.invalidFile) {
        try ConfigurationStore.decode(Data(#"{"schemaVersion":12,"snapEdgeActivationDistance":"wide"}"#.utf8))
    }
}

private let placementActionIDsBeforeTabCommands = [
    "leftHalf", "rightHalf", "topHalf", "bottomHalf",
    "leftThird", "centerThird", "rightThird", "leftTwoThirds", "rightTwoThirds",
    "topLeftQuarter", "topRightQuarter", "bottomLeftQuarter", "bottomRightQuarter",
    "topLeftSixth", "topCenterSixth", "topRightSixth",
    "bottomLeftSixth", "bottomCenterSixth", "bottomRightSixth",
    "maximize", "almostMaximize", "center", "centerResize", "previousDisplay", "nextDisplay",
    "moveLeft", "moveRight", "moveUp", "moveDown", "growWidth", "shrinkWidth", "growHeight", "shrinkHeight", "restore",
]

@Test func oldShortcutOrderAndWheelAssignmentsSurviveAddingTabCommands() throws {
    var saved = BetterTileConfiguration()
    saved.shortcuts = placementActionIDsBeforeTabCommands.reversed().compactMap(WindowAction.init(rawValue:))
        .map { ShortcutBinding(action: $0, shortcut: nil) }
    saved.shortcuts[0].shortcut = .init(keyCode: 11, modifiers: [.control, .command], keyLabel: "B")
    saved.layoutWheel.levelCount = .two
    saved.layoutWheel.innerSlots = [.repairBento, nil, .windowAction(.center), nil, nil, nil, nil, .windowAction(.restore)]
    saved.layoutWheel.outerSlots = [nil, .windowAction(.nextDisplay), nil, nil, .windowAction(.moveLeft), nil, nil, nil]
    saved.menuBarActions = [.restore, .center, .leftHalf]
    let restored = try ConfigurationStore.decode(JSONEncoder().encode(saved))
    #expect(restored == saved)
    #expect(restored.shortcuts.map(\.action) == saved.shortcuts.map(\.action))
    #expect(restored.shortcuts.filter { $0.action.isTabCommand }.isEmpty)
    #expect(restored.layoutWheel == saved.layoutWheel)
    #expect(try ConfigurationStore.decode(JSONEncoder().encode(restored)) == saved)
}

