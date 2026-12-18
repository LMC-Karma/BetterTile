import BetterTileTestSupport
import AppKit
import Testing
import SwiftUI
@testable import BetterTileCore
@testable import BetterTileMacOS

@Test(.macOSTestApplication) func dividerHandleIsSuppressedWhenAFloatingWindowCoversIt() {
    let handle = BTRect(x: 490, y: 300, width: 20, height: 56)
    let settings = BTRect(x: 300, y: 180, width: 700, height: 520)
    let besideHandle = BTRect(x: 520, y: 300, width: 200, height: 200)

    #expect(DividerHandleOcclusion.isCovered(handle, by: [settings]))
    #expect(!DividerHandleOcclusion.isCovered(handle, by: [besideHandle]))

    let displayID = DisplayID(rawValue: "main")
    let managed = WindowSnapshot(
        id: WindowID(rawValue: "managed"),
        processIdentifier: 1,
        frame: BTRect(x: 0, y: 0, width: 500, height: 800),
        displayID: displayID
    )
    let floating = WindowSnapshot(
        id: WindowID(rawValue: "floating"),
        processIdentifier: 2,
        frame: settings,
        displayID: displayID
    )
    #expect(DividerHandleOcclusion.obscuringFrames(
        in: [managed, floating],
        excluding: [managed.id]
    ) == [settings])
}

@Test(.macOSTestApplication) func dividerGripUsesThreefoldStraightGrowthAndShortSpanCap() {
    #expect(DividerHandleGeometry.straightLength(span: 0...200, active: false) == 56)
    #expect(DividerHandleGeometry.straightLength(span: 0...200, active: true) == 168)
    #expect(DividerHandleGeometry.straightLength(span: 0...90, active: true) == 90)
}

@Test(.macOSTestApplication, arguments: [2.0, 6.0, 12.0])
func junctionGripKeepsACompactTargetAndCapsEachExistingArm(thickness: Double) {
    let center = BTPoint(x: 100, y: 100)
    let boundaries = [
        boundary("vertical", axis: .vertical, coordinate: 100, start: 80, end: 150),
        boundary("horizontal", axis: .horizontal, coordinate: 100, start: 80, end: 100),
    ]
    let restingArms = DividerHandleGeometry.junctionArmLengths(
        center: center,
        boundaries: boundaries,
        active: false,
        thickness: thickness
    )
    let activeArms = DividerHandleGeometry.junctionArmLengths(
        center: center,
        boundaries: boundaries,
        active: true,
        thickness: thickness
    )
    let resting = DividerHandleGeometry.junctionFrame(
        center: center,
        armLengths: restingArms,
        thickness: thickness
    )
    let active = DividerHandleGeometry.junctionFrame(
        center: center,
        armLengths: activeArms,
        thickness: thickness
    )

    let acquisition = DividerHandleGeometry.junctionAcquisitionFrame(center: center)
    #expect(resting.minX <= acquisition.minX)
    #expect(resting.minY <= acquisition.minY)
    #expect(resting.maxX >= acquisition.maxX)
    #expect(resting.maxY >= acquisition.maxY)
    #expect(Set(activeArms.keys) == [.up, .down, .left])
    #expect(activeArms[.right] == nil)
    #expect(activeArms[.down] == 36)
    #expect(activeArms[.up] == 20 - max(1, thickness / 2))
    #expect(activeArms[.left] == 20 - max(1, thickness / 2))
    #expect(active.minX >= 80)
    #expect(active.maxX <= 100 + max(16, thickness / 2))
    #expect(active.minY >= 80)
    #expect(active.maxY <= 150)
}

@Test(.macOSTestApplication) func junctionAcquisitionIncludesSquareCornersAndAnEmptyTQuadrant() throws {
    let verticalID = UUID()
    let horizontalID = UUID()
    let boundaries = [
        boundary(
            "vertical", axis: .vertical, coordinate: 100, start: 40, end: 160,
            branchID: verticalID
        ),
        boundary(
            "left-arm", axis: .horizontal, coordinate: 100, start: 40, end: 100,
            branchID: horizontalID
        ),
    ]

    let interaction = try #require(DividerInteractionResolver.resolve(
        at: BTPoint(x: 116, y: 84),
        in: boundaries,
        hitWidth: 18,
        adjacencyTolerance: 6
    ))
    guard case .junction = interaction.kind else {
        Issue.record("The complete 32-point target must select the T junction.")
        return
    }
    let arms = DividerHandleGeometry.junctionArmLengths(
        center: BTPoint(x: 100, y: 100),
        boundaries: interaction.boundaries,
        active: false,
        thickness: 6
    )
    #expect(Set(arms.keys) == [.up, .down, .left])
}

@Test(.macOSTestApplication) func junctionWinsInsideItsTargetAndStraightBoundaryWinsOutside() throws {
    let boundaries = [
        boundary("vertical", axis: .vertical, coordinate: 100, start: 40, end: 160),
        boundary("horizontal", axis: .horizontal, coordinate: 100, start: 40, end: 160),
    ]
    let junction = try #require(DividerInteractionResolver.resolve(
        at: BTPoint(x: 115, y: 115), in: boundaries, hitWidth: 18, adjacencyTolerance: 6
    ))
    let straight = try #require(DividerInteractionResolver.resolve(
        at: BTPoint(x: 100, y: 130), in: boundaries, hitWidth: 18, adjacencyTolerance: 6
    ))
    guard case .junction = junction.kind else {
        Issue.record("An eligible junction has priority inside its target.")
        return
    }
    #expect(straight.kind == .vertical)
}

@Test(.macOSTestApplication) func fourWayJunctionRetainsEveryMeetingBentoBranch() throws {
    let boundaries = [
        boundary("v-top", axis: .vertical, coordinate: 100, start: 0, end: 100),
        boundary("v-bottom", axis: .vertical, coordinate: 100, start: 100, end: 200),
        boundary("h-left", axis: .horizontal, coordinate: 100, start: 0, end: 100),
        boundary("h-right", axis: .horizontal, coordinate: 100, start: 100, end: 200),
    ]
    let interaction = try #require(DividerInteractionResolver.resolve(
        at: BTPoint(x: 100, y: 100), in: boundaries, hitWidth: 18, adjacencyTolerance: 6
    ))
    #expect(interaction.boundaries.map(\.id).sorted() == boundaries.map(\.id).sorted())
    let arms = DividerHandleGeometry.junctionArmLengths(
        center: BTPoint(x: 100, y: 100),
        boundaries: interaction.boundaries,
        active: false,
        thickness: 6
    )
    #expect(Set(arms.keys) == Set(DividerHandleArm.allCases))
}

@Test(.macOSTestApplication) func lockedOtherDisplayAndNearbyNonintersectionsCannotCreateAJunction() throws {
    let vertical = boundary("vertical", axis: .vertical, coordinate: 100, start: 40, end: 160)
    let locked = boundary(
        "locked", axis: .horizontal, coordinate: 100, start: 40, end: 160, isLocked: true
    )
    let otherDisplay = boundary(
        "other-display", display: "other", axis: .horizontal,
        coordinate: 100, start: 40, end: 160
    )
    let nearby = boundary(
        "nearby", axis: .horizontal, coordinate: 100, start: 40, end: 90
    )
    for candidate in [locked, otherDisplay, nearby] {
        let interaction = try #require(DividerInteractionResolver.resolve(
            at: BTPoint(x: 100, y: 100),
            in: [vertical, candidate],
            hitWidth: 18,
            adjacencyTolerance: 6
        ))
        guard case .junction = interaction.kind else { continue }
        Issue.record("An ineligible or cross-display boundary created a junction.")
    }
}

@Test(.macOSTestApplication) func overlappingJunctionTargetsUseDistanceThenAStableCenterTieBreak() throws {
    let boundaries = [
        boundary("v100", axis: .vertical, coordinate: 100, start: 40, end: 160),
        boundary("h100", axis: .horizontal, coordinate: 100, start: 40, end: 160),
        boundary("v108", axis: .vertical, coordinate: 108, start: 40, end: 160),
        boundary("h108", axis: .horizontal, coordinate: 100, start: 101, end: 170),
    ]
    let nearest = try #require(DividerInteractionResolver.resolve(
        at: BTPoint(x: 107, y: 100), in: boundaries, hitWidth: 18, adjacencyTolerance: 2
    ))
    let tied = try #require(DividerInteractionResolver.resolve(
        at: BTPoint(x: 104, y: 100), in: boundaries, hitWidth: 18, adjacencyTolerance: 2
    ))
    #expect(nearest.boundaries.contains { $0.id == "v108" })
    #expect(tied.boundaries.contains { $0.id == "v100" })
}


@Test(.macOSTestApplication, arguments: [0.0, 1.0, 6.0, 12.0], [false, true])
func actualBentoPaneGapsStillAcquireJunctions(gap: Double, fourWay: Bool) throws {
    let ids = ["a", "b", "c", "d"].map { WindowID(rawValue: $0) }
    let state = BentoLayoutState(root: .partition(BentoPartition(
        axis: .vertical,
        first: .partition(BentoPartition(axis: .horizontal, first: .leaf(ids[0]), second: .leaf(ids[1]))),
        second: fourWay
            ? .partition(BentoPartition(axis: .horizontal, first: .leaf(ids[2]), second: .leaf(ids[3])))
            : .leaf(ids[2])
    )), metrics: BentoLayoutMetrics(paneGap: gap))
    let bounds = BTRect(x: 0, y: 0, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    let windows = state.placements(in: bounds).map {
        WindowSnapshot(id: $0.windowID, processIdentifier: 1, frame: $0.frame, displayID: display)
    }
    let boundaries = BentoBoundaryResolver().boundaries(
        state: state, windows: windows, displayID: display, bounds: bounds
    )
    let interaction = try #require(DividerInteractionResolver.resolve(
        at: BTPoint(x: 400, y: 300), in: boundaries,
        hitWidth: 18, adjacencyTolerance: 6, paneGap: gap
    ))
    guard case .junction = interaction.kind else {
        Issue.record("Real pane gaps must not turn a junction into a straight divider.")
        return
    }
    #expect(Set(interaction.boundaries.compactMap(\.branchID)).count == (fourWay ? 3 : 2))
    #expect(interaction.boundaries.count == (fourWay ? 3 : 2))
    let arms = DividerHandleGeometry.junctionArmLengths(
        center: BTPoint(x: 400, y: 300), boundaries: interaction.boundaries,
        active: true, thickness: 6
    )
    #expect(Set(arms.keys) == (fourWay ? Set(DividerHandleArm.allCases) : [.up, .down, .left]))
}

@Test(.macOSTestApplication) @MainActor func dragUpdatesDoNotCompleteTheGripAnimationEarly() async throws {
    let grip = DividerHandleView(
        frame: CGRect(x: 0, y: 0, width: 20, height: 168),
        mode: .vertical(restingLength: 56, activeLength: 168), thickness: 6
    )
    grip.reduceMotion = { false }
    await withCheckedContinuation { continuation in
        grip.setActive(true, animated: true) { continuation.resume() }
        grip.setActive(true, animated: false)
        #expect(grip.stretchProgress < 1)
    }
    #expect(grip.stretchProgress == 1)
    await withCheckedContinuation { continuation in
        grip.setActive(false, animated: true) { continuation.resume() }
        grip.setActive(false, animated: false)
        #expect(grip.stretchProgress > 0)
    }
    #expect(grip.stretchProgress == 0)
}

@Test(.macOSTestApplication) @MainActor func reducedMotionCompletesGripTransitionsImmediately() {
    let grip = DividerHandleView(
        frame: CGRect(x: 0, y: 0, width: 20, height: 168),
        mode: .vertical(restingLength: 56, activeLength: 168), thickness: 6
    )
    grip.reduceMotion = { true }
    var completions = 0
    grip.setActive(true, animated: true) { completions += 1 }
    #expect(grip.stretchProgress == 1)
    #expect(completions == 1)
    grip.setActive(false, animated: true) { completions += 1 }
    #expect(grip.stretchProgress == 0)
    #expect(completions == 2)
}

@Test(.macOSTestApplication, arguments: [2.0, 6.0, 12.0], [false, true]) @MainActor
func junctionPanelContainsRenderedCapsules(thickness: Double, glass: Bool) throws {
    let center = BTPoint(x: 100, y: 100)
    let mainFrame = CGRect(x: 0, y: 0, width: 1000, height: 800)
    var configuration = BetterTileConfiguration()
    configuration.dividerThickness = thickness
    configuration.overlayAppearance.useLiquidGlass = glass
    let controller = DividerOverlayController(
        coordinator: WindowCoordinator(system: FakeWindowSystem()), configuration: configuration
    )
    for fourWay in [false, true] {
        for span in [24.0, 200.0] {
            let boundaries = [
                boundary("v", axis: .vertical, coordinate: 100, start: 100 - span, end: 100 + span),
                boundary("h", axis: .horizontal, coordinate: 100, start: 100 - span,
                         end: fourWay ? 100 + span : 100),
            ]
            let interaction = try #require(DividerInteractionResolver.resolve(
                at: center, in: boundaries, hitWidth: max(18, thickness * 3), adjacencyTolerance: 6
            ))
            for active in [false, true] {
                let frame = controller.handleFrame(for: interaction, near: center, active: active)
                let appKitFrame = CoordinateConverter.toAppKit(frame, mainScreenFrame: mainFrame)
                let mode = controller.handleMode(for: interaction, topLeftFrame: frame, mainScreenFrame: mainFrame)
                let view = DividerHandleView(frame: CGRect(origin: .zero, size: appKitFrame.size),
                                             mode: mode, thickness: thickness)
                view.displayOptions = { (false, false) }
                view.overlayAppearance = configuration.overlayAppearance
                view.setActive(active, animated: false)
                view.layoutSubtreeIfNeeded()
                #expect(view.knobRects.count == 2)
                #expect(view.knobRects.allSatisfy { view.bounds.contains($0) })
                if case let .junction(localCenter, _, _) = mode {
                    #expect(localCenter.x + appKitFrame.minX == CGFloat(center.x))
                    #expect(localCenter.y + appKitFrame.minY == mainFrame.maxY - CGFloat(center.y))
                } else { Issue.record("Expected a junction handle.") }
                if span == 200 {
                    // The input frame keeps its earlier width; the lens inside it is thinner.
                    let restingWidth = min(16, max(12, thickness + 4))
                    let width = glass ? min(restingWidth + 6, max(18, 3 * thickness) - 2) : thickness
                    if active { #expect(frame.size.width == (fourWay ? 72 + width : 52 + width / 2)) }
                    else if fourWay { #expect(frame.size.width == max(32, 24 + width)) }
                }
                if span == 24 {
                    #expect(view.knobRects.allSatisfy {
                        $0.minX + appKitFrame.minX >= center.x - span
                            && $0.maxX + appKitFrame.minX <= center.x + span
                            && $0.minY + appKitFrame.minY >= mainFrame.maxY - center.y - span
                            && $0.maxY + appKitFrame.minY <= mainFrame.maxY - center.y + span
                    })
                }
            }
        }
    }
}

@Test(.macOSTestApplication) @MainActor func changingGlassDuringJunctionDragRefreshesChromeWithoutWindowWrites() throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let display = DisplayID(rawValue: "main")
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let ids = ["a", "b", "c"].map { WindowID(rawValue: $0) }
    let state = BentoLayoutState(root: .partition(BentoPartition(
        axis: .vertical,
        first: .partition(BentoPartition(axis: .horizontal, first: .leaf(ids[0]), second: .leaf(ids[1]))),
        second: .leaf(ids[2])
    )))
    system.windows = state.placements(in: bounds).map {
        WindowSnapshot(id: $0.windowID, processIdentifier: 1, frame: $0.frame, displayID: display)
    }
    var configuration = BetterTileConfiguration()
    configuration.dividerThickness = 2
    configuration.overlayAppearance.useLiquidGlass = false
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: configuration)
    controller.bentoStateProvider = { _ in state }
    let boundaries = BentoBoundaryResolver().boundaries(state: state, windows: system.windows, displayID: display, bounds: bounds)
    let center = BTPoint(x: bounds.midX, y: bounds.midY)
    let interaction = try #require(DividerInteractionResolver.resolve(
        at: center, in: boundaries, hitWidth: 18, adjacencyTolerance: 6
    ))
    controller.beginGesture(interaction: interaction, at: center)
    defer { controller.hideAndCancel() }
    #expect(controller.isDragging)
    let view = try #require(controller.visibleHandleView)
    let panel = try #require(view.window)
    view.setActive(false, animated: false)
    view.setActive(true, animated: false)
    let frames = system.windows.map(\.frame)
    let writes = system.frameWriteCounts
    let originalFrame = panel.frame
    for glass in [true, false] {
        controller.configuration.overlayAppearance.useLiquidGlass = glass
        #expect(controller.isDragging)
        #expect(system.windows.map(\.frame) == frames)
        #expect(system.frameWriteCounts == writes)
        #expect(view.drawingState?.frame.size.height == (glass ? 88 : 74))
        #expect(panel.frame == originalFrame)
        #expect(panel.frame.midY == originalFrame.midY)
        view.setActive(true, animated: false)
        view.layoutSubtreeIfNeeded()
        #expect(view.knobRects.allSatisfy { CGRect(origin: .zero, size: view.drawingState!.frame.size).contains($0) })
    }
    controller.configuration.overlayAppearance.useLiquidGlass = true
    // The lens follows the setting; the junction input keeps its earlier size.
    for (thickness, panelHeight) in [(2.0, 88.0), (6, 88), (10, 92), (12, 94)] {
        controller.configuration.dividerThickness = thickness
        #expect(controller.isDragging)
        #expect(system.frameWriteCounts == writes)
        #expect(system.windows.map(\.frame) == frames)
        #expect(view.knobRects[0].height == CGFloat(thickness + 4))
        #expect(view.drawingState?.frame.size.height == CGFloat(panelHeight))
        #expect(panel.frame == originalFrame)
        for strength in [0.0, 0.5, 1] {
            controller.configuration.overlayAppearance.strength = strength
            #expect(view.overlayAppearance.strength == strength)
            #expect(view.knobRects[0].height == CGFloat(thickness + 4))
            #expect(system.frameWriteCounts == writes)
        }
    }

}

@Test(.macOSTestApplication) func junctionGrabOffsetIsPreservedAndEachBranchMovesOnce() {
    let v = boundary("v", axis: .vertical, coordinate: 100, start: 0, end: 200)
    let h = boundary("h", axis: .horizontal, coordinate: 100, start: 0, end: 200)
    let interaction = DividerInteraction(boundaries: [v, v, h], kind: .vertical)
    let coordinates = interaction.branchCoordinates(from: BTPoint(x: 115, y: 84), to: BTPoint(x: 125, y: 104))
    #expect(coordinates.count == 2)
    #expect(coordinates[v.branchID!] == 110)
    #expect(coordinates[h.branchID!] == 120)
}

@Test(.macOSTestApplication) func paneGapCannotJoinUnrelatedOrDistantBranches() {
    let v = boundary("v", axis: .vertical, coordinate: 100, start: 0, end: 200)
    var h = boundary("h", axis: .horizontal, coordinate: 100, start: 0, end: 94)
    let point = BTPoint(x: 100, y: 100)
    #expect(DividerInteractionResolver.resolve(at: point, in: [v, h], hitWidth: 18, adjacencyTolerance: 6, paneGap: 12)?.kind == .vertical)
    h.beforeWindowIDs = v.beforeWindowIDs
    h.spanEnd = 93
    #expect(DividerInteractionResolver.resolve(at: point, in: [v, h], hitWidth: 18, adjacencyTolerance: 6, paneGap: 12)?.kind == .vertical)
}

@Test(.macOSTestApplication, arguments: DividerPreviewShape.allCases, [0.0, 12.0])
func previewShapesRetainTheirArmsAndFollowAcceptedGeometry(shape: DividerPreviewShape, gap: Double) {
    let sample = shape.sample(in: BTRect(x: 0, y: 0, width: 600, height: 250), position: CGPoint(x: 0.35, y: 0.65), paneGap: gap)
    #expect(sample.placements.count == (shape == .plus ? 4 : (shape == .vertical || shape == .horizontal ? 2 : 3)))
    for boundary in sample.boundaries {
        #expect(abs(boundary.coordinate - (boundary.axis == .vertical ? sample.center.x : sample.center.y)) < 0.001)
    }
    let expected: Set<DividerHandleArm> = switch shape {
    case .vertical: [.up, .down]
    case .horizontal: [.left, .right]
    case .plus: Set(DividerHandleArm.allCases)
    case .up: [.left, .right, .up]
    case .down: [.left, .right, .down]
    case .left: [.up, .down, .left]
    case .right: [.up, .down, .right]
    }
    let arms = DividerHandleGeometry.junctionArmLengths(center: sample.center, boundaries: sample.boundaries, active: true, thickness: 6)
    #expect(Set(arms.keys) == expected)
}

/// The preview letters its sample windows in reading order inside the 8 pt stage inset, whatever the
/// engine names them: Plus reads A B over C D.
@Test(.macOSTestApplication) @MainActor func dividerPreviewLabelsWindowsInReadingOrderInsideTheStageInset() {
    let inset = DividerResizePreview.windowInset
    let bounds = BTRect(x: inset, y: inset, width: 600 - inset * 2, height: 250 - inset * 2)
    let sample = DividerPreviewShape.plus.sample(in: bounds, position: CGPoint(x: 0.5, y: 0.5), paneGap: 4)
    let labels = DividerResizePreview.readingOrderLabels(sample.placements)
    let byLabel = Dictionary(uniqueKeysWithValues: sample.placements.map { (labels[$0.windowID] ?? "?", $0.frame) })
    #expect(Set(byLabel.keys) == ["A", "B", "C", "D"])
    if let a = byLabel["A"], let b = byLabel["B"], let c = byLabel["C"], let d = byLabel["D"] {
        #expect(a.minX < b.minX && abs(a.minY - b.minY) < 1)
        #expect(c.minY > a.minY && abs(c.minX - a.minX) < 1 && d.minX > c.minX)
    }
    for placement in sample.placements {
        #expect(placement.frame.minX >= inset - 0.5 && placement.frame.minY >= inset - 0.5)
        #expect(placement.frame.maxX <= 600 - inset + 0.5 && placement.frame.maxY <= 250 - inset + 0.5)
    }
}

@Test(.macOSTestApplication) @MainActor func nativeResizePreviewFitsAndRenders() throws {
    let view = NSHostingView(rootView: DividerResizePreview(thickness: 6, feedback: .ghost, paneGap: 6).padding(16))
    view.frame = CGRect(x: 0, y: 0, width: 680, height: 390)
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    #expect(view.fittingSize.height <= 390)
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    #expect(png.count > 2_000)
    if let path = ProcessInfo.processInfo.environment["BETTERTILE_PREVIEW_SNAPSHOT_PATH"] {
        try png.write(to: URL(fileURLWithPath: path))
    }
}

enum DividerTestEnding: CaseIterable {
    case commit, rapidCommit, cancel, participantLoss, stationaryParticipantLoss, failedAcquisition
}

/// The gesture installs Escape monitors and orders real panels, so the test holds the MacOS UI lease.
/// It injects the Escape monitors and the display link: a real Escape pressed anywhere on the machine
/// reaches a real monitor while another test runs `NSApplication.run()`, and cancels every gesture in
/// flight. The test also never suspends, so no other test interleaves with it.
@Test(.macOSTestApplication, .macOSUI, arguments: [ResizeFeedbackMode.ghost, .live], DividerTestEnding.allCases)
@MainActor func dividerGestureCommitsOrRollsBackWithTheFakeWindowSystem(feedback: ResizeFeedbackMode, ending: DividerTestEnding) throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let ids = ["a", "b", "c", "d"].map { WindowID(rawValue: $0) }
    let state = BentoLayoutState(root: .partition(BentoPartition(
        axis: .vertical,
        first: .partition(BentoPartition(axis: .horizontal, first: .leaf(ids[0]), second: .leaf(ids[1]))),
        second: .partition(BentoPartition(axis: .horizontal, first: .leaf(ids[2]), second: .leaf(ids[3])))
    )), metrics: BentoLayoutMetrics(paneGap: 12))
    system.windows = state.placements(in: bounds).map {
        WindowSnapshot(id: $0.windowID, processIdentifier: 1, frame: $0.frame, displayID: display)
    }
    let original = system.windows.map(\.frame)
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = feedback
    config.bentoInnerGap = 12
    let coordinator = WindowCoordinator(system: system)
    let displayTicks = ResizeDisplayLink(automatic: false, maximumRate: { _ in 120 })
    let controller = DividerOverlayController(
        coordinator: coordinator,
        configuration: config,
        displayTicks: displayTicks,
        addGlobalKeyMonitor: { _ in NSObject() },
        addLocalKeyMonitor: { _ in NSObject() },
        removeKeyMonitor: { _ in }
    )
    controller.bentoStateProvider = { _ in state }
    let boundaries = BentoBoundaryResolver().boundaries(state: state, windows: system.windows, displayID: display, bounds: bounds)
    let start = BTPoint(x: bounds.midX + 14, y: bounds.midY - 12)
    let interaction = try #require(DividerInteractionResolver.resolve(at: start, in: boundaries, hitWidth: 18, adjacencyTolerance: 6, paneGap: 12))
    system.targetedSnapshotsFail = ending == .failedAcquisition
    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    if ending == .failedAcquisition {
        #expect(!controller.isDragging)
        #expect(system.frameWriteCounts.isEmpty)
        return
    }
    #expect(controller.isDragging)
    #expect(displayTicks.cadence?.preferred == (feedback == .live ? 120 : nil))
    #expect(system.frameWriteCounts.isEmpty)
    let screen = try #require(NSScreen.screens.first)
    for delta in [20.0, 50.0] {
        controller.drag(to: CGPoint(x: start.x + delta, y: screen.frame.maxY - (start.y + delta)))
        // A display tick between samples, as the display link delivers it. A rapid release has none.
        if ending == .commit || ending == .cancel { displayTicks.fire() }
    }
    if feedback == .ghost { #expect(system.frameWriteCounts.isEmpty) }
    if ending == .participantLoss {
        coordinator.removeClosedWindow(try #require(system.windows.last).id)
        system.windows.removeLast()
        controller.drag(to: CGPoint(x: start.x + 60, y: screen.frame.maxY - (start.y + 60)))
        controller.displayTick()
        #expect(!controller.isDragging)
        #expect(system.windows.map(\.frame) == Array(original.dropLast()))
        return
    } else if ending == .stationaryParticipantLoss {
        // A window-list refresh reports the closure without a pointer sample.
        coordinator.removeClosedWindow(try #require(system.windows.last).id)
        system.windows.removeLast()
        controller.refresh(boundaries: boundaries)
        #expect(!controller.isDragging)
        #expect(system.windows.map(\.frame) == Array(original.dropLast()))
        return
    } else if ending == .cancel {
        if feedback == .live {
            #expect(system.windows.map(\.frame) != original, "Live ticks must move frames before cancellation tests rollback")
            #expect(!system.frameWriteCounts.isEmpty)
        }
        controller.cancelActiveGesture()
        #expect(system.windows.map(\.frame) == original)
    } else {
        controller.end()
        let accepted = BentoBoundaryResolver().boundaries(state: state, windows: system.windows, displayID: display, bounds: bounds)
        #expect(!accepted.isEmpty)
        #expect(accepted.allSatisfy { abs($0.coordinate - (($0.axis == .vertical ? bounds.midX : bounds.midY) + 50)) < 0.001 })
        #expect(system.windows.map(\.frame) != original)
        let writes = system.frameWriteCounts
        controller.end()
        #expect(system.frameWriteCounts == writes)
    }
    #expect(!controller.isDragging)
}

@Test(.macOSTestApplication) @MainActor func liveDividerAppliesOnlyTheLatestSampleOnEachDisplayTickAndFlushesRelease() throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let left = WindowID(rawValue: "left")
    let right = WindowID(rawValue: "right")
    system.windows = [
        WindowSnapshot(
            id: left,
            processIdentifier: 1,
            frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600),
            displayID: display
        ),
        WindowSnapshot(
            id: right,
            processIdentifier: 2,
            frame: BTRect(x: bounds.midX, y: bounds.minY, width: 400, height: 600),
            displayID: display
        ),
    ]
    var configuration = BetterTileConfiguration()
    configuration.resizeFeedbackMode = .live
    var elapsed = 0.0
    let displayTicks = ResizeDisplayLink(automatic: false, maximumRate: { _ in 120 }, now: {
        defer { elapsed += 0.012 }
        return elapsed
    })
    let controller = DividerOverlayController(
        coordinator: WindowCoordinator(system: system),
        configuration: configuration,
        displayTicks: displayTicks
    )
    let boundary = BoundaryDescriptor(
        id: "live-test",
        displayID: display,
        axis: .vertical,
        coordinate: bounds.midX,
        spanStart: bounds.minY,
        spanEnd: bounds.maxY,
        beforeWindowIDs: [left],
        afterWindowIDs: [right]
    )
    let interaction = DividerInteraction(boundaries: [boundary], kind: .vertical)
    let start = BTPoint(x: bounds.midX, y: bounds.midY)
    let screen = try #require(NSScreen.screens.first)
    func appKitPoint(delta: Double) -> CGPoint {
        CGPoint(x: start.x + delta, y: screen.frame.maxY - start.y)
    }

    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    for delta in 1...120 {
        controller.drag(to: appKitPoint(delta: Double(delta) / 2))
    }

    #expect(system.frameWriteCounts.isEmpty)
    displayTicks.fire()
    #expect(displayTicks.cadence?.preferred == 120)
    // The shrinking window takes the sample first. The growing window
    // trails by one tick, so it never covers its neighbour.
    #expect(system.frameWriteCounts == [right: 1])
    #expect(system.windows.first(where: { $0.id == right })?.frame.minX == bounds.midX + 60)
    #expect((system.windows.first(where: { $0.id == left })?.frame.maxX ?? .infinity) <= bounds.midX + 60)
    displayTicks.fire()
    #expect(displayTicks.cadence?.preferred == 60)
    #expect(system.frameWriteCounts == [left: 1, right: 1])
    #expect(system.windows.first(where: { $0.id == left })?.frame.maxX == bounds.midX + 60)

    for delta in 121...240 {
        controller.drag(to: appKitPoint(delta: Double(delta) / 2))
    }
    #expect(system.frameWriteCounts == [left: 1, right: 1])

    controller.end(at: appKitPoint(delta: 140))
    #expect(system.frameWriteCounts == [left: 2, right: 2])
    #expect(system.windows.first(where: { $0.id == left })?.frame.maxX == bounds.midX + 140)
    #expect(system.windows.first(where: { $0.id == right })?.frame.minX == bounds.midX + 140)
}

@Test(.macOSTestApplication, arguments: [ResizeFeedbackMode.ghost, .live], [true, false]) @MainActor
func dividerEscapeCancelsBeforeReleaseFromEitherKeyMonitor(feedback: ResizeFeedbackMode, useLocalMonitor: Bool) throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "escape-display")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let state = BentoLayoutState(root: .partition(BentoPartition(
        axis: .vertical,
        first: .leaf(WindowID(rawValue: "left")),
        second: .leaf(WindowID(rawValue: "right"))
    )))
    system.windows = state.placements(in: bounds).map {
        WindowSnapshot(id: $0.windowID, processIdentifier: 1, frame: $0.frame, displayID: display)
    }
    let baseline = system.windows.map(\.frame)
    var configuration = BetterTileConfiguration()
    configuration.resizeFeedbackMode = feedback
    let displayTicks = ResizeDisplayLink(automatic: false)
    var globalHandler: (@MainActor (UInt16) -> Void)?
    var localHandler: (@MainActor (UInt16) -> Bool)?
    var removedMonitors = 0
    let controller = DividerOverlayController(
        coordinator: WindowCoordinator(system: system),
        configuration: configuration,
        displayTicks: displayTicks,
        addGlobalKeyMonitor: { handler in
            globalHandler = handler
            return NSObject()
        },
        addLocalKeyMonitor: { handler in
            localHandler = handler
            return NSObject()
        },
        removeKeyMonitor: { _ in removedMonitors += 1 }
    )
    controller.bentoStateProvider = { _ in state }
    var commits = 0
    controller.bentoStateChangedHandler = { _, _, _, _ in commits += 1 }
    let boundaries = state.boundaries(in: bounds, displayID: display)
    let start = BTPoint(x: bounds.midX, y: bounds.midY)
    let interaction = try #require(DividerInteractionResolver.resolve(
        at: start, in: boundaries, hitWidth: 18, adjacencyTolerance: 6
    ))
    let screen = try #require(NSScreen.screens.first)
    let dragPoint = CGPoint(x: start.x + 60, y: screen.frame.maxY - start.y)
    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    #expect(controller.isDragging)
    controller.drag(to: dragPoint)
    displayTicks.fire()
    #expect((system.windows.map(\.frame) != baseline) == (feedback == .live))
    #expect(localHandler?(42) == false)
    globalHandler?(42)
    #expect(controller.isDragging)

    if useLocalMonitor {
        #expect(localHandler?(53) == true)
    } else {
        globalHandler?(53)
    }
    // Cancellation must complete before the next AppKit event can commit.
    #expect(!controller.isDragging)
    controller.end(at: dragPoint)
    displayTicks.fire()

    #expect(system.windows.map(\.frame) == baseline)
    #expect(commits == 0)
    #expect(removedMonitors == 2)
    if feedback == .ghost { #expect(system.frameWriteCounts.isEmpty) }
}

private func boundary(
    _ id: String,
    display: String = "main",
    axis: SplitAxis,
    coordinate: Double,
    start: Double,
    end: Double,
    isLocked: Bool = false,
    branchID: UUID? = UUID()
) -> BoundaryDescriptor {
    BoundaryDescriptor(
        id: id,
        displayID: DisplayID(rawValue: display),
        axis: axis,
        coordinate: coordinate,
        spanStart: start,
        spanEnd: end,
        beforeWindowIDs: [WindowID(rawValue: "\(id)-before")],
        afterWindowIDs: [WindowID(rawValue: "\(id)-after")],
        isLocked: isLocked,
        branchID: branchID
    )
}

enum DividerLimitCase: CaseIterable { case straight, junction, linked }

@Test(.macOSTestApplication, arguments: [ResizeFeedbackMode.ghost, .live], DividerLimitCase.allCases)
@MainActor func dividerTurnsOrangeWhenANeighborIsAlreadyAtItsMinimum(feedback: ResizeFeedbackMode, shape: DividerLimitCase) throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let ids = ["a", "b", "c", "d"].map { WindowID(rawValue: $0) }
    let state = BentoLayoutState(root: .partition(BentoPartition(
        axis: .vertical,
        first: .partition(BentoPartition(axis: .horizontal, first: .leaf(ids[0]), second: .leaf(ids[1]))),
        second: .partition(BentoPartition(axis: .horizontal, first: .leaf(ids[2]), second: .leaf(ids[3])))
    )), metrics: BentoLayoutMetrics(paneGap: 12))
    let linked = shape == .linked
    system.windows = linked
        ? [
            WindowSnapshot(id: ids[0], processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600), displayID: display),
            WindowSnapshot(id: ids[2], processIdentifier: 1, frame: BTRect(x: bounds.minX + 400, y: bounds.minY, width: 400, height: 600), displayID: display),
        ]
        : state.placements(in: bounds).map { WindowSnapshot(id: $0.windowID, processIdentifier: 1, frame: $0.frame, displayID: display) }
    // The right column already sits at its minimum width.
    for index in system.windows.indices where [ids[2], ids[3]].contains(system.windows[index].id) {
        system.windows[index].constraints = WindowConstraints(minimumSize: BTSize(width: system.windows[index].frame.size.width, height: 80))
    }
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = feedback
    config.bentoInnerGap = 12
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: config)
    if !linked { controller.bentoStateProvider = { _ in state } }
    let boundaries = linked
        ? [BoundaryDescriptor(
            id: "native", displayID: display, axis: .vertical, coordinate: bounds.minX + 400,
            spanStart: bounds.minY, spanEnd: bounds.maxY, beforeWindowIDs: [ids[0]], afterWindowIDs: [ids[2]]
        )]
        : BentoBoundaryResolver().boundaries(state: state, windows: system.windows, displayID: display, bounds: bounds)
    let start = shape == .junction
        ? BTPoint(x: bounds.midX, y: bounds.midY)
        : BTPoint(x: bounds.midX, y: bounds.minY + 80)
    let interaction = try #require(DividerInteractionResolver.resolve(at: start, in: boundaries, hitWidth: 18, adjacencyTolerance: 6, paneGap: linked ? 0 : 12))
    if shape == .junction { guard case .junction = interaction.kind else { Issue.record("Expected a junction"); return } }
    let screen = try #require(NSScreen.screens.first)

    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    #expect(!controller.dragLimit.isLimited)
    // Moving away from the minimum is not limited.
    controller.drag(to: CGPoint(x: start.x - 30, y: screen.frame.maxY - start.y))
    controller.displayTick()
    #expect(!controller.dragLimit.isLimited)
    // Pushing into the window at its minimum turns the drag orange.
    controller.drag(to: CGPoint(x: start.x + 50, y: screen.frame.maxY - start.y))
    controller.displayTick()
    #expect(controller.dragLimit.width)
    #expect(controller.dragLimit.blockedTowardPositive)
    if feedback == .ghost {
        #expect(controller.limitedGhostWindowIDs.contains(ids[2]))
        #expect(!controller.limitedGhostWindowIDs.contains(ids[0]))
    }
    controller.end()
    #expect(!controller.dragLimit.isLimited)
    #expect(controller.limitedGhostWindowIDs.isEmpty)
}

@Test(.macOSTestApplication) @MainActor func limitedDividerCursorShowsOnlyTheOpenDirection() {
    let grip = DividerHandleView(
        frame: CGRect(x: 0, y: 0, width: 20, height: 168),
        mode: .vertical(restingLength: 56, activeLength: 168), thickness: 6
    )
    #expect(grip.cursor == .columnResize)
    grip.setLimit(DragLimit(width: true, blockedTowardPositive: true))
    #expect(grip.cursor == .columnResize(directions: .left))
    grip.setLimit(DragLimit())
    #expect(grip.cursor == .columnResize)
}

@Test(.macOSTestApplication) @MainActor func liveDragLearnsAnUnreportedMinimumOnlyForThatGesture() throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    system.windows = [
        WindowSnapshot(id: left, processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600), displayID: display),
        WindowSnapshot(id: right, processIdentifier: 2, frame: BTRect(x: bounds.minX + 400, y: bounds.minY, width: 400, height: 600), displayID: display),
    ]
    // The right application refuses to go below 340 but reports only the default minimum.
    system.enforcedMinimumWidths[right] = 340
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .live
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: config)
    // Ticks arrive 60 ms apart, past the floor for a proven refusal.
    controller.clock = steppingClock()
    var willBegin = 0
    controller.gestureWillBeginHandler = { willBegin += 1 }
    let boundary = BoundaryDescriptor(
        id: "native", displayID: display, axis: .vertical, coordinate: bounds.minX + 400,
        spanStart: bounds.minY, spanEnd: bounds.maxY, beforeWindowIDs: [left], afterWindowIDs: [right]
    )
    let start = BTPoint(x: bounds.minX + 400, y: bounds.minY + 80)
    let interaction = try #require(DividerInteractionResolver.resolve(at: start, in: [boundary], hitWidth: 18, adjacencyTolerance: 6, paneGap: 0))
    let screen = try #require(NSScreen.screens.first)
    func drag(_ dx: Double) {
        controller.drag(to: CGPoint(x: start.x + dx, y: screen.frame.maxY - start.y))
        controller.displayTick()
    }

    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    #expect(willBegin == 1)
    drag(20)
    #expect(!controller.dragLimit.isLimited)
    // The application holds 340 on two ticks in a row: that is a refusal.
    drag(90)
    #expect(!controller.dragLimit.isLimited)
    drag(100)
    #expect(controller.dragLimit.width)
    #expect(controller.dragLimit.blockedTowardPositive)
    drag(120)
    controller.end()
    let leftFrame = try #require(system.windows.first { $0.id == left }?.frame)
    let rightFrame = try #require(system.windows.first { $0.id == right }?.frame)
    // The divider stopped where the application stopped: no overlap.
    #expect(rightFrame.size.width == 340)
    #expect(abs(leftFrame.maxX - rightFrame.minX) < 0.5)
    #expect(!controller.dragLimit.isLimited)

    // The next gesture starts from the reported minimum again.
    controller.beginGesture(interaction: interaction, at: BTPoint(x: rightFrame.minX, y: start.y))
    #expect(willBegin == 2)
    controller.cancelActiveGesture()
}

/// A ghost preview cannot show a minimum the application never reported.
/// The release commit measures the refusal and solves the layout again, so
/// the windows do not overlap.
@Test(.macOSTestApplication) @MainActor func ghostReleaseSolvesAgainWhenAWindowRefusesItsSize() throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    system.roundsSizesAndReportsReadback = true
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    system.windows = [
        WindowSnapshot(id: left, processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600), displayID: display),
        WindowSnapshot(id: right, processIdentifier: 2, frame: BTRect(x: bounds.minX + 400, y: bounds.minY, width: 400, height: 600), displayID: display),
    ]
    system.enforcedMinimumWidths[right] = 340
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .ghost
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: config)
    let boundary = BoundaryDescriptor(
        id: "native", displayID: display, axis: .vertical, coordinate: bounds.minX + 400,
        spanStart: bounds.minY, spanEnd: bounds.maxY, beforeWindowIDs: [left], afterWindowIDs: [right]
    )
    let start = BTPoint(x: bounds.minX + 400, y: bounds.minY + 80)
    let interaction = try #require(DividerInteractionResolver.resolve(at: start, in: [boundary], hitWidth: 18, adjacencyTolerance: 6, paneGap: 0))
    let screen = try #require(NSScreen.screens.first)

    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    controller.drag(to: CGPoint(x: start.x + 120, y: screen.frame.maxY - start.y))
    controller.displayTick()
    controller.end()
    let leftFrame = try #require(system.windows.first { $0.id == left }?.frame)
    let rightFrame = try #require(system.windows.first { $0.id == right }?.frame)
    #expect(rightFrame.size.width == 340)
    #expect(abs(leftFrame.maxX - rightFrame.minX) < 0.5, "left \(leftFrame) right \(rightFrame)")
}

/// A window that has not applied the release write yet still reads back
/// at its baseline size. That is not a refusal: the release is not solved
/// again around the old size.
/// The release commit measures a refusal, but the corrective solve cannot
/// read the windows. The release fails as a whole: every window returns to
/// its baseline instead of keeping the uncorrected first commit.
@Test(.macOSTestApplication) @MainActor func ghostReleaseUndoesTheCommitWhenItsCorrectionIsCancelled() throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    system.roundsSizesAndReportsReadback = true
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    system.windows = [
        WindowSnapshot(id: left, processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600), displayID: display),
        WindowSnapshot(id: right, processIdentifier: 2, frame: BTRect(x: bounds.minX + 400, y: bounds.minY, width: 400, height: 600), displayID: display),
    ]
    let earlier = BTRect(x: bounds.minX, y: bounds.minY, width: 300, height: 600)
    let baseline = system.windows.map(\.frame)
    system.enforcedMinimumWidths[right] = 340
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .ghost
    let coordinator = WindowCoordinator(system: system)
    // An earlier snap gives the left window one Restore step.
    system.windows[0].frame = earlier
    #expect(coordinator.applyPlacements([Placement(windowID: left, frame: baseline[0])]).isApplied)
    let controller = DividerOverlayController(coordinator: coordinator, configuration: config)
    let boundary = BoundaryDescriptor(
        id: "native", displayID: display, axis: .vertical, coordinate: bounds.minX + 400,
        spanStart: bounds.minY, spanEnd: bounds.maxY, beforeWindowIDs: [left], afterWindowIDs: [right]
    )
    let start = BTPoint(x: bounds.minX + 400, y: bounds.minY + 80)
    let interaction = try #require(DividerInteractionResolver.resolve(at: start, in: [boundary], hitWidth: 18, adjacencyTolerance: 6, paneGap: 0))
    let screen = try #require(NSScreen.screens.first)
    var changed = false
    controller.layoutChangedHandler = { _, _ in changed = true }
    var rollbackReports = 0
    controller.rollbackFailureHandler = { _, _ in rollbackReports += 1 }

    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    controller.drag(to: CGPoint(x: start.x + 120, y: screen.frame.maxY - start.y))
    controller.displayTick()
    // Reads fail once the first commit has written the refusing window.
    system.targetedSnapshotHandler = { _ in
        if system.frameWriteCounts[right, default: 0] >= 1, system.frameWriteCounts[left, default: 0] >= 1 {
            system.targetedSnapshotsFail = true
        }
    }
    controller.end()
    system.targetedSnapshotsFail = false
    // The cancelled correction restores nothing itself: a Ghost transaction
    // has no live changes. The release restores the baseline exactly once.
    #expect(system.windows.map(\.frame) == baseline)
    #expect(rollbackReports == 0)
    #expect(!changed)
    // The failed release left no Restore step behind: Restore returns the
    // window to the earlier frame.
    system.focusedWindowID = left
    guard case let .ready(plan) = coordinator.plan(.restore) else {
        Issue.record("Restore should be available")
        return
    }
    #expect(coordinator.perform(plan).isApplied)
    #expect(system.windows.first { $0.id == left }?.frame == earlier)
}

@Test(.macOSTestApplication) @MainActor func ghostReleaseDoesNotLearnAMinimumFromAnUnchangedWindow() throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    system.roundsSizesAndReportsReadback = true
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    system.windows = [
        WindowSnapshot(id: left, processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600), displayID: display),
        WindowSnapshot(id: right, processIdentifier: 2, frame: BTRect(x: bounds.minX + 400, y: bounds.minY, width: 400, height: 600), displayID: display),
    ]
    system.ignoredFrameWriteCounts[right] = 100
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .ghost
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: config)
    let boundary = BoundaryDescriptor(
        id: "native", displayID: display, axis: .vertical, coordinate: bounds.minX + 400,
        spanStart: bounds.minY, spanEnd: bounds.maxY, beforeWindowIDs: [left], afterWindowIDs: [right]
    )
    let start = BTPoint(x: bounds.minX + 400, y: bounds.minY + 80)
    let interaction = try #require(DividerInteractionResolver.resolve(at: start, in: [boundary], hitWidth: 18, adjacencyTolerance: 6, paneGap: 0))
    let screen = try #require(NSScreen.screens.first)

    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    controller.drag(to: CGPoint(x: start.x + 120, y: screen.frame.maxY - start.y))
    controller.displayTick()
    controller.end()
    let leftFrame = try #require(system.windows.first { $0.id == left }?.frame)
    #expect(leftFrame.size.width == 520, "left \(leftFrame)")
}

/// A window that grew on the release commit can show a late size from an
/// earlier write, not a refusal of this one, so the release is not solved
/// again at once. A native linked release has no settlement: once the delay
/// has passed, the window still holds its size, and the release is solved
/// again once with that minimum. Both windows end inside the display, they
/// do not overlap, and Restore has exactly one step.
@Test(.macOSTestApplication) @MainActor func ghostReleaseCorrectsAWindowThatGrewOnlyAfterTheDelay() async throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    system.roundsSizesAndReportsReadback = true
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    system.windows = [
        WindowSnapshot(id: left, processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600), displayID: display),
        WindowSnapshot(id: right, processIdentifier: 2, frame: BTRect(x: bounds.minX + 400, y: bounds.minY, width: 400, height: 600), displayID: display),
    ]
    let baseline = system.windows.map(\.frame)
    // The right window reads back 500 wide: larger than its 400 pt baseline.
    system.enforcedMinimumWidths[right] = 500
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .ghost
    let coordinator = WindowCoordinator(system: system)
    let controller = DividerOverlayController(coordinator: coordinator, configuration: config)
    let boundary = BoundaryDescriptor(
        id: "native", displayID: display, axis: .vertical, coordinate: bounds.minX + 400,
        spanStart: bounds.minY, spanEnd: bounds.maxY, beforeWindowIDs: [left], afterWindowIDs: [right]
    )
    let start = BTPoint(x: bounds.minX + 400, y: bounds.minY + 80)
    let interaction = try #require(DividerInteractionResolver.resolve(at: start, in: [boundary], hitWidth: 18, adjacencyTolerance: 6, paneGap: 0))
    let screen = try #require(NSScreen.screens.first)

    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    controller.drag(to: CGPoint(x: start.x + 120, y: screen.frame.maxY - start.y))
    controller.displayTick()
    controller.end()
    // No correction at release: the grown size is not yet evidence.
    #expect(system.windows.first { $0.id == left }?.frame.size.width == 520)
    #expect(system.frameWriteCounts[left] == 1)

    await controller.releaseVerificationTask?.value
    let leftFrame = try #require(system.windows.first { $0.id == left }?.frame)
    let rightFrame = try #require(system.windows.first { $0.id == right }?.frame)
    #expect(rightFrame.size.width == 500, "right \(rightFrame)")
    #expect(abs(leftFrame.maxX - rightFrame.minX) < 0.5, "left \(leftFrame) right \(rightFrame)")
    for frame in [leftFrame, rightFrame] {
        #expect(frame.minX >= bounds.minX && frame.maxX <= bounds.maxX, "\(frame)")
    }
    #expect(BentoLayoutVerifier.overlappingWindowIDs([left: leftFrame, right: rightFrame]).isEmpty)
    // One Restore step returns the release to its baseline; there is no second.
    system.focusedWindowID = left
    guard case let .ready(plan) = coordinator.plan(.restore) else {
        Issue.record("Restore should be available")
        return
    }
    #expect(plan.targetFrame == baseline[0])
    #expect(coordinator.perform(plan).isApplied)
    guard case .unavailable = coordinator.plan(.restore) else {
        Issue.record("Restore should have only one step")
        return
    }
}

/// Builds a native linked Ghost release whose right window reads back wider
/// than its new pane, as `minimumWidth` requires.
@MainActor private func grownGhostRelease(minimumWidth: Double) throws
    -> (system: FakeWindowSystem, coordinator: WindowCoordinator, controller: DividerOverlayController, baseline: [BTRect]) {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    system.roundsSizesAndReportsReadback = true
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    system.windows = [
        WindowSnapshot(id: left, processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600), displayID: display),
        WindowSnapshot(id: right, processIdentifier: 2, frame: BTRect(x: bounds.minX + 400, y: bounds.minY, width: 400, height: 600), displayID: display),
    ]
    let baseline = system.windows.map(\.frame)
    system.enforcedMinimumWidths[right] = minimumWidth
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .ghost
    let coordinator = WindowCoordinator(system: system)
    let controller = DividerOverlayController(coordinator: coordinator, configuration: config)
    let boundary = BoundaryDescriptor(
        id: "native", displayID: display, axis: .vertical, coordinate: bounds.minX + 400,
        spanStart: bounds.minY, spanEnd: bounds.maxY, beforeWindowIDs: [left], afterWindowIDs: [right]
    )
    let start = BTPoint(x: bounds.minX + 400, y: bounds.minY + 80)
    let interaction = try #require(DividerInteractionResolver.resolve(at: start, in: [boundary], hitWidth: 18, adjacencyTolerance: 6, paneGap: 0))
    let screen = try #require(NSScreen.screens.first)
    controller.beginGesture(interaction: interaction, at: start)
    controller.drag(to: CGPoint(x: start.x + 120, y: screen.frame.maxY - start.y))
    controller.displayTick()
    controller.end()
    return (system, coordinator, controller, baseline)
}

/// A window the user moves, or resizes from a corner that keeps its origin,
/// within the delay is not a refusal: the delayed check ends without
/// changing it back.
@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func ghostReleaseCheckLeavesAWindowTheUserMoved(resized: Bool) async throws {
    let (system, _, controller, _) = try grownGhostRelease(minimumWidth: 500)
    defer { controller.hideAndCancel() }
    let right = WindowID(rawValue: "right")
    let index = try #require(system.windows.firstIndex { $0.id == right })
    if resized { system.windows[index].frame.size.height -= 40 } else { system.windows[index].frame.origin.y += 40 }
    let moved = system.windows[index].frame
    await controller.releaseVerificationTask?.value
    #expect(system.windows[index].frame == moved)
    #expect(system.frameWriteCounts[WindowID(rawValue: "left")] == 1)
}

/// Another write to a released window supersedes the delayed check, which
/// then changes nothing.
@Test(.macOSTestApplication) @MainActor func ghostReleaseCheckGivesUpAfterAnotherWrite() async throws {
    let (system, coordinator, controller, baseline) = try grownGhostRelease(minimumWidth: 500)
    defer { controller.hideAndCancel() }
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    // Rewrite the left window's own frame: every frame still matches the
    // release, so only the newer write can end the check.
    let leftFrame = try #require(system.windows.first { $0.id == left }?.frame)
    let generation = coordinator.mutationGeneration(for: left)
    #expect(coordinator.applyPlacements([Placement(windowID: left, frame: leftFrame)]).isApplied)
    #expect(coordinator.mutationGeneration(for: left) != generation)
    #expect(system.windows.first { $0.id == left }?.frame != baseline[0])
    let frames = system.windows.map(\.frame)
    let writes = system.frameWriteCounts
    await controller.releaseVerificationTask?.value
    #expect(system.windows.map(\.frame) == frames)
    #expect(system.frameWriteCounts == writes)
    #expect(system.windows.first { $0.id == right }?.frame.size.width == 500)
}

/// A native linked Live Resize release has no settlement either. A window
/// that grew while the gesture ran, and still holds that size 0.25 s after
/// the release, is solved for once: both windows end inside the display
/// without overlap, and Restore has exactly one step.
@Test(.macOSTestApplication) @MainActor func liveReleaseCorrectsAWindowThatGrewAfterTheDelay() async throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    system.roundsSizesAndReportsReadback = true
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    system.windows = [
        WindowSnapshot(id: left, processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600), displayID: display),
        WindowSnapshot(id: right, processIdentifier: 2, frame: BTRect(x: bounds.minX + 400, y: bounds.minY, width: 400, height: 600), displayID: display),
    ]
    let baseline = system.windows.map(\.frame)
    system.enforcedMinimumWidths[right] = 500
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .live
    let coordinator = WindowCoordinator(system: system)
    let controller = DividerOverlayController(coordinator: coordinator, configuration: config)
    defer { controller.hideAndCancel() }
    let boundary = BoundaryDescriptor(
        id: "native", displayID: display, axis: .vertical, coordinate: bounds.minX + 400,
        spanStart: bounds.minY, spanEnd: bounds.maxY, beforeWindowIDs: [left], afterWindowIDs: [right]
    )
    let start = BTPoint(x: bounds.minX + 400, y: bounds.minY + 80)
    let interaction = try #require(DividerInteractionResolver.resolve(at: start, in: [boundary], hitWidth: 18, adjacencyTolerance: 6, paneGap: 0))
    let screen = try #require(NSScreen.screens.first)
    controller.beginGesture(interaction: interaction, at: start)
    controller.drag(to: CGPoint(x: start.x + 120, y: screen.frame.maxY - start.y))
    controller.displayTick()
    controller.end()
    let task = try #require(controller.releaseVerificationTask)
    await task.value
    let leftFrame = try #require(system.windows.first { $0.id == left }?.frame)
    let rightFrame = try #require(system.windows.first { $0.id == right }?.frame)
    #expect(rightFrame.size.width == 500, "right \(rightFrame)")
    #expect(abs(leftFrame.maxX - rightFrame.minX) < 0.5, "left \(leftFrame) right \(rightFrame)")
    for frame in [leftFrame, rightFrame] {
        #expect(frame.minX >= bounds.minX && frame.maxX <= bounds.maxX, "\(frame)")
    }
    system.focusedWindowID = left
    guard case let .ready(plan) = coordinator.plan(.restore) else {
        Issue.record("Restore should be available")
        return
    }
    #expect(plan.targetFrame == baseline[0])
    #expect(coordinator.perform(plan).isApplied)
    guard case .unavailable = coordinator.plan(.restore) else {
        Issue.record("Restore should have only one step")
        return
    }
}

/// A refusal that no contained layout fits returns the windows to their
/// frames from before the gesture, and the release leaves no Restore step.
@Test(.macOSTestApplication) @MainActor func ghostReleaseRollbackRemovesItsRestoreStep() async throws {
    let (system, coordinator, controller, baseline) = try grownGhostRelease(minimumWidth: 700)
    defer { controller.hideAndCancel() }
    let left = WindowID(rawValue: "left")
    await controller.releaseVerificationTask?.value
    #expect(system.windows.first { $0.id == left }?.frame == baseline[0])
    system.focusedWindowID = left
    guard case .unavailable = coordinator.plan(.restore) else {
        Issue.record("The rolled-back release should leave no Restore step")
        return
    }
}

/// The application took a 350 pt width on the first tick and then applies
/// further widths late. Two readbacks of the same 350 pt are a kept size,
/// not a refusal, until the size has held for the confirmation delay.
@Test(.macOSTestApplication) @MainActor func liveDragDoesNotLearnASizeAppliedLate() async throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    system.windows = [
        WindowSnapshot(id: left, processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600), displayID: display),
        WindowSnapshot(id: right, processIdentifier: 2, frame: BTRect(x: bounds.minX + 400, y: bounds.minY, width: 400, height: 600), displayID: display),
    ]
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .live
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: config)
    // The test sets the refusal clock, so a stalled main thread cannot age
    // the evidence.
    var now = 0.0
    controller.clock = { now }
    let boundary = BoundaryDescriptor(
        id: "native", displayID: display, axis: .vertical, coordinate: bounds.minX + 400,
        spanStart: bounds.minY, spanEnd: bounds.maxY, beforeWindowIDs: [left], afterWindowIDs: [right]
    )
    let start = BTPoint(x: bounds.minX + 400, y: bounds.minY + 80)
    let interaction = try #require(DividerInteractionResolver.resolve(at: start, in: [boundary], hitWidth: 18, adjacencyTolerance: 6, paneGap: 0))
    let screen = try #require(NSScreen.screens.first)
    func drag(_ dx: Double, at time: Double) {
        now = time
        controller.drag(to: CGPoint(x: start.x + dx, y: screen.frame.maxY - start.y))
        controller.displayTick()
    }

    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    drag(50, at: 0)
    #expect(system.windows.first { $0.id == right }?.frame.size.width == 350)
    system.sizeApplicationDelays[right] = .seconds(60)
    drag(100, at: 0.02)
    drag(120, at: 0.1)
    #expect(!controller.dragLimit.isLimited)
    drag(130, at: 0.2)
    #expect(!controller.dragLimit.isLimited)
    // A size still held after the delay is a refusal for this gesture.
    drag(140, at: 0.02 + WindowMinimumSizeLearner.clampConfirmationDelay)
    #expect(controller.dragLimit.width)
}

/// At 120 Hz a 60 Hz application can report one lagging length on two
/// ticks in a row. A shrink that stopped short is a refusal only when a
/// tick at least `provenRefusalFloor` later still holds it.
@Test(.macOSTestApplication) @MainActor func liveDragNeedsTimeBetweenTwoHeldTicks() throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    system.windows = [
        WindowSnapshot(id: left, processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600), displayID: display),
        WindowSnapshot(id: right, processIdentifier: 2, frame: BTRect(x: bounds.minX + 400, y: bounds.minY, width: 400, height: 600), displayID: display),
    ]
    system.enforcedMinimumWidths[right] = 340
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .live
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: config)
    var now = 0.0
    controller.clock = { now }
    let boundary = BoundaryDescriptor(
        id: "native", displayID: display, axis: .vertical, coordinate: bounds.minX + 400,
        spanStart: bounds.minY, spanEnd: bounds.maxY, beforeWindowIDs: [left], afterWindowIDs: [right]
    )
    let start = BTPoint(x: bounds.minX + 400, y: bounds.minY + 80)
    let interaction = try #require(DividerInteractionResolver.resolve(at: start, in: [boundary], hitWidth: 18, adjacencyTolerance: 6, paneGap: 0))
    let screen = try #require(NSScreen.screens.first)
    func drag(_ dx: Double, at time: Double) {
        now = time
        controller.drag(to: CGPoint(x: start.x + dx, y: screen.frame.maxY - start.y))
        controller.displayTick()
    }

    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    drag(90, at: 0)
    drag(95, at: 1.0 / 120)
    #expect(!controller.dragLimit.isLimited)
    drag(100, at: DividerOverlayController.provenRefusalFloor)
    #expect(controller.dragLimit.width)
}

@Test(.macOSTestApplication) @MainActor func ignoredLiveResizesDoNotBecomeMinimumSizes() throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    system.windows = [
        WindowSnapshot(id: left, processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600), displayID: display),
        WindowSnapshot(id: right, processIdentifier: 2, frame: BTRect(x: bounds.minX + 400, y: bounds.minY, width: 400, height: 600), displayID: display),
    ]
    // A successful AX call can leave the application window unchanged.
    system.ignoredFrameWriteCounts[right] = 100
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .live
    system.roundsSizesAndReportsReadback = true
    let ticks = ResizeDisplayLink(automatic: false, maximumRate: { _ in 120 }, now: { 0 })
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system),
                                              configuration: config, displayTicks: ticks)
    var willBegin = 0
    controller.gestureWillBeginHandler = { willBegin += 1 }
    let boundary = BoundaryDescriptor(
        id: "native", displayID: display, axis: .vertical, coordinate: bounds.minX + 400,
        spanStart: bounds.minY, spanEnd: bounds.maxY, beforeWindowIDs: [left], afterWindowIDs: [right]
    )
    let start = BTPoint(x: bounds.minX + 400, y: bounds.minY + 80)
    let interaction = try #require(DividerInteractionResolver.resolve(at: start, in: [boundary], hitWidth: 18, adjacencyTolerance: 6, paneGap: 0))
    let screen = try #require(NSScreen.screens.first)
    func drag(_ dx: Double) {
        controller.drag(to: CGPoint(x: start.x + dx, y: screen.frame.maxY - start.y))
        controller.displayTick()
    }

    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    #expect(willBegin == 1)
    drag(20)
    #expect(ticks.cadence?.preferred == 120)
    #expect(!controller.dragLimit.isLimited)
    drag(90)
    #expect(ticks.cadence?.preferred == 60)
    drag(100)
    #expect(!controller.dragLimit.isLimited)
    // Once writes work again the pane can shrink below its unchanged baseline.
    system.ignoredFrameWriteCounts[right] = 0
    drag(120)
    #expect(!controller.dragLimit.isLimited)
    #expect(system.windows.first { $0.id == right }?.frame.size.width == 280)

}

@Test(.macOSTestApplication, arguments: [SplitAxis.vertical, .horizontal])
@MainActor func liveJunctionRefusalLimitsOnlyTheHeldAxis(axis: SplitAxis) throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let ids = ["a", "b", "c", "d"].map { WindowID(rawValue: $0) }
    let state = BentoLayoutState(root: .partition(BentoPartition(
        axis: .vertical,
        first: .partition(BentoPartition(axis: .horizontal, first: .leaf(ids[0]), second: .leaf(ids[1]))),
        second: .partition(BentoPartition(axis: .horizontal, first: .leaf(ids[2]), second: .leaf(ids[3])))
    )), metrics: BentoLayoutMetrics(paneGap: 0))
    system.windows = state.placements(in: bounds).map {
        WindowSnapshot(id: $0.windowID, processIdentifier: 1, frame: $0.frame, displayID: display)
    }
    if axis == .vertical {
        for id in [ids[2], ids[3]] { system.enforcedMinimumWidths[id] = 340 }
    } else {
        for id in [ids[1], ids[3]] { system.enforcedMinimumHeights[id] = 240 }
    }
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .live
    config.bentoInnerGap = 0
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: config)
    // Ticks arrive 60 ms apart, past the floor for a proven refusal.
    controller.clock = steppingClock()
    controller.bentoStateProvider = { _ in state }
    let boundaries = BentoBoundaryResolver().boundaries(state: state, windows: system.windows, displayID: display, bounds: bounds)
    let start = BTPoint(x: bounds.midX, y: bounds.midY)
    let interaction = try #require(DividerInteractionResolver.resolve(
        at: start, in: boundaries, hitWidth: 18, adjacencyTolerance: 6, paneGap: 0
    ))
    guard case .junction = interaction.kind else { Issue.record("Expected a junction"); return }
    let screen = try #require(NSScreen.screens.first)
    func drag(_ distance: Double) {
        // The other axis moves in the opposite direction without a refusal.
        let dx = axis == .vertical ? distance : -30
        let dy = axis == .horizontal ? distance : -30
        controller.drag(to: CGPoint(x: start.x + dx, y: screen.frame.maxY - start.y - dy))
        controller.displayTick()
    }
    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    drag(90)
    #expect(!controller.dragLimit.isLimited)
    drag(100)
    #expect(controller.dragLimit.width == (axis == .vertical))
    #expect(controller.dragLimit.height == (axis == .horizontal))
    #expect(controller.dragLimit.blockedTowardPositive)
}

/// A tick that only completes a trailing write does not write the
/// refusing window again, so its earlier readback is not a second refusal.
@Test(.macOSTestApplication) @MainActor func aTrailingTickIsNotASecondRefusal() throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    system.windows = [
        WindowSnapshot(id: left, processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600), displayID: display),
        WindowSnapshot(id: right, processIdentifier: 2, frame: BTRect(x: bounds.midX, y: bounds.minY, width: 400, height: 600), displayID: display),
    ]
    system.enforcedMinimumWidths[right] = 340
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .live
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: config)
    // Ticks arrive 60 ms apart, past the floor for a proven refusal.
    controller.clock = steppingClock()
    let boundary = BoundaryDescriptor(
        id: "native", displayID: display, axis: .vertical, coordinate: bounds.midX,
        spanStart: bounds.minY, spanEnd: bounds.maxY, beforeWindowIDs: [left], afterWindowIDs: [right]
    )
    let start = BTPoint(x: bounds.midX, y: bounds.minY + 80)
    let interaction = try #require(DividerInteractionResolver.resolve(
        at: start, in: [boundary], hitWidth: 18, adjacencyTolerance: 6, paneGap: 0
    ))
    let screen = try #require(NSScreen.screens.first)
    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    controller.drag(to: CGPoint(x: start.x + 90, y: screen.frame.maxY - start.y))
    controller.displayTick()
    #expect(!controller.dragLimit.isLimited)
    // The pointer stays; this tick only completes the growing window.
    controller.displayTick()
    #expect(!controller.dragLimit.isLimited)
    controller.drag(to: CGPoint(x: start.x + 100, y: screen.frame.maxY - start.y))
    controller.displayTick()
    #expect(controller.dragLimit.width)
}

@Test(.macOSTestApplication, arguments: [false, true])
@MainActor func liveRefusalRequiresConsecutiveShrinkingTicks(missingReading: Bool) throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    system.windows = [
        WindowSnapshot(id: left, processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600), displayID: display),
        WindowSnapshot(id: right, processIdentifier: 2, frame: BTRect(x: bounds.midX, y: bounds.minY, width: 400, height: 600), displayID: display),
    ]
    system.enforcedMinimumWidths[right] = 340
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .live
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: config)
    // Ticks arrive 60 ms apart, past the floor for a proven refusal.
    controller.clock = steppingClock()
    let boundary = BoundaryDescriptor(
        id: "native", displayID: display, axis: .vertical, coordinate: bounds.midX,
        spanStart: bounds.minY, spanEnd: bounds.maxY, beforeWindowIDs: [left], afterWindowIDs: [right]
    )
    let start = BTPoint(x: bounds.midX, y: bounds.minY + 80)
    let interaction = try #require(DividerInteractionResolver.resolve(
        at: start, in: [boundary], hitWidth: 18, adjacencyTolerance: 6, paneGap: 0
    ))
    let screen = try #require(NSScreen.screens.first)
    func drag(_ dx: Double) {
        controller.drag(to: CGPoint(x: start.x + dx, y: screen.frame.maxY - start.y))
        controller.displayTick()
    }
    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    drag(90)
    #expect(!controller.dragLimit.isLimited)
    if missingReading {
        system.targetedSnapshotsFail = true
        drag(95)
        system.targetedSnapshotsFail = false
    } else {
        drag(0)
    }
    #expect(!controller.dragLimit.isLimited)
    drag(90)
    #expect(!controller.dragLimit.isLimited)
    drag(100)
    #expect(controller.dragLimit.width)
}

@Test(.macOSTestApplication) @MainActor func junctionCursorFollowsTheJunctionShape() {
    func cursor(_ arms: [DividerHandleArm]) -> NSCursor {
        let lengths = Dictionary(uniqueKeysWithValues: arms.map { ($0, 12.0) })
        return DividerHandleView(
            frame: CGRect(x: 0, y: 0, width: 80, height: 80),
            mode: .junction(center: CGPoint(x: 40, y: 40), resting: lengths, active: lengths), thickness: 6
        ).cursor
    }
    #expect(cursor([.up, .down, .left, .right]) == .frameResize(position: .topLeft, directions: .all))
    // Arms up and left only: the junction ends both dividers at its bottom right.
    #expect(cursor([.up, .left, .right]) == .frameResize(position: .bottomLeft, directions: .all))
    #expect(cursor([.up, .down, .left]) == .frameResize(position: .topRight, directions: .all))
    #expect(cursor([.up, .left]) == .frameResize(position: .bottomRight, directions: .all))
}

@Test(.macOSTestApplication, arguments: [ResizeFeedbackMode.ghost, .live], [(false, false), (false, true), (true, false), (true, true)]) @MainActor
func bentoDividerReportsLiveTreesAndRestoresTheStartWithoutACommit(feedback: ResizeFeedbackMode, scenario: (commit: Bool, displaced: Bool)) throws {
    let (commit, displaced) = scenario
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "live-tree-display")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let state = BentoLayoutState(root: .partition(BentoPartition(
        axis: .vertical,
        first: .leaf(WindowID(rawValue: "left")),
        second: .leaf(WindowID(rawValue: "right"))
    )))
    system.windows = state.placements(in: bounds).map {
        WindowSnapshot(id: $0.windowID, processIdentifier: 1, frame: $0.frame, displayID: display)
    }
    if displaced {
        // A native edge resize can leave the selected tab away from its pane
        // edge. Pane-derived handles must still acquire a Bento transaction.
        system.windows[0].frame.size.width -= 80
    }
    var configuration = BetterTileConfiguration()
    configuration.resizeFeedbackMode = feedback
    let displayTicks = ResizeDisplayLink(automatic: false)
    let controller = DividerOverlayController(
        coordinator: WindowCoordinator(system: system),
        configuration: configuration,
        displayTicks: displayTicks
    )
    controller.bentoStateProvider = { _ in state }
    var reported: [(display: DisplayID, tree: BentoLayoutState, bounds: BTRect)] = []
    controller.bentoStateLiveHandler = { reported.append(($0, $1, $2)) }
    var committed: BentoLayoutState?
    controller.bentoStateChangedHandler = { _, tree, _, _ in committed = tree }
    let start = BTPoint(x: bounds.midX, y: bounds.midY)
    let interaction = try #require(DividerInteractionResolver.resolve(
        at: start, in: state.boundaries(in: bounds, displayID: display), hitWidth: 18, adjacencyTolerance: 6
    ))
    let screen = try #require(NSScreen.screens.first)
    let dragPoint = CGPoint(x: start.x + 60, y: screen.frame.maxY - start.y)
    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    #expect(reported.isEmpty)
    controller.drag(to: dragPoint)
    displayTicks.fire()
    // Tabbed strips follow each accepted sample, before any commit.
    let moved = try #require(reported.last)
    #expect(moved.display == display)
    #expect(moved.bounds == bounds)
    #expect(committed == nil)
    let coordinate = try #require(moved.tree.boundaries(in: bounds, displayID: display).first?.coordinate)
    #expect(abs(coordinate - (bounds.midX + 60)) < 0.5)

    if commit {
        controller.end(at: dragPoint)
        #expect(committed == moved.tree)
        #expect(reported.last?.tree == moved.tree)
    } else {
        controller.cancelActiveGesture()
        #expect(committed == nil)
        #expect(reported.last?.tree == state)
    }
}

@MainActor
@Test(.macOSTestApplication) func tabbedChromeDoesNotOccludeDividerButSettingsDoes() {
    let frame = CGRect(x: 490, y: 300, width: 20, height: 56)
    let chrome = VisibleDividerTestWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
    let settings = VisibleDividerTestWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
    chrome.testNumber = 101
    settings.testNumber = 102
    #expect(!DividerOverlayController.ownWindowCoversHandle(frame, windows: [chrome], excluding: [chrome.windowNumber]))
    #expect(DividerOverlayController.ownWindowCoversHandle(frame, windows: [chrome, settings], excluding: [chrome.windowNumber]))
    settings.ignoresMouseEvents = true
    #expect(!DividerOverlayController.ownWindowCoversHandle(frame, windows: [chrome, settings], excluding: [chrome.windowNumber]))
}

@MainActor
private final class VisibleDividerTestWindow: NSWindow {
    var testNumber = 0
    override var windowNumber: Int { testNumber }
    override var isVisible: Bool { true }
}

@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func liveDividerReleaseRecomputesANewlyLearnedMinimum(height: Bool) throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "release-minimum")
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds)]
    system.windows = [
        WindowSnapshot(id: left, processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: height ? 800 : 400, height: height ? 300 : 600), displayID: display),
        WindowSnapshot(id: right, processIdentifier: 2, frame: BTRect(x: bounds.minX + (height ? 0 : 400), y: bounds.minY + (height ? 300 : 0), width: height ? 800 : 400, height: height ? 300 : 600), displayID: display),
    ]
    if height { system.enforcedMinimumHeights[right] = 240 }
    else { system.enforcedMinimumWidths[right] = 340 }
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .live
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: config)
    // Ticks arrive 60 ms apart, past the floor for a proven refusal.
    controller.clock = steppingClock()
    defer { controller.hideAndCancel() }
    let boundary = BoundaryDescriptor(id: "native", displayID: display, axis: height ? .horizontal : .vertical,
        coordinate: height ? bounds.midY : bounds.midX,
        spanStart: height ? bounds.minX : bounds.minY, spanEnd: height ? bounds.maxX : bounds.maxY,
        beforeWindowIDs: [left], afterWindowIDs: [right])
    let start = BTPoint(x: bounds.midX, y: bounds.midY)
    let interaction = try #require(DividerInteractionResolver.resolve(at: start, in: [boundary], hitWidth: 18, adjacencyTolerance: 6))
    let screen = try #require(NSScreen.screens.first)
    controller.beginGesture(interaction: interaction, at: start)
    try #require(controller.isDragging)
    controller.drag(to: CGPoint(x: start.x + (height ? 0 : 90), y: screen.frame.maxY - start.y - (height ? 90 : 0)))
    controller.displayTick()
    // Release is the second held sample. No subsequent display tick can
    // repair geometry after the gesture has ended.
    controller.end(at: CGPoint(x: start.x + (height ? 0 : 100), y: screen.frame.maxY - start.y - (height ? 100 : 0)))
    let leftFrame = try #require(system.windows.first { $0.id == left }?.frame)
    let rightFrame = try #require(system.windows.first { $0.id == right }?.frame)
    #expect(height ? rightFrame.size.height == 240 : rightFrame.size.width == 340)
    #expect(height ? abs(leftFrame.maxY - rightFrame.minY) < 0.5 : abs(leftFrame.maxX - rightFrame.minX) < 0.5)
}

/// A divider commit keeps a fixed-size window at its size, centred in its
/// new pane; resizable windows still fill theirs.
@Test(.macOSTestApplication) @MainActor func dividerPlacementsKeepFixedSizeWindowsCentred() {
    let display = DisplayID(rawValue: "main")
    let fixed = WindowSnapshot(id: WindowID(rawValue: "calculator"), processIdentifier: 1,
                               frame: BTRect(x: 0, y: 0, width: 230, height: 408), displayID: display,
                               constraints: WindowConstraints(isResizable: false))
    let other = WindowSnapshot(id: WindowID(rawValue: "other"), processIdentifier: 2,
                               frame: BTRect(x: 0, y: 0, width: 400, height: 400), displayID: display)
    let placements = [Placement(windowID: fixed.id, frame: BTRect(x: 0, y: 64, width: 900, height: 900)),
                      Placement(windowID: other.id, frame: BTRect(x: 906, y: 64, width: 900, height: 900))]
    let kept = DividerOverlayController.keepingFixedSizes(placements, windows: [fixed, other])
    #expect(kept[0].frame == BTRect(x: 335, y: 310, width: 230, height: 408))
    #expect(kept[1] == placements[1])
}

/// A divider cannot shrink a pane below the fixed-size window in it, so the
/// window never covers the neighbour that grew.
@Test(.macOSTestApplication) @MainActor func dividerStopsAtAFixedSizeWindow() throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    system.windows = [
        WindowSnapshot(id: left, processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600),
                       displayID: display, constraints: WindowConstraints(isResizable: false)),
        WindowSnapshot(id: right, processIdentifier: 2, frame: BTRect(x: bounds.minX + 400, y: bounds.minY, width: 400, height: 600), displayID: display),
    ]
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .ghost
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: config)
    let boundary = BoundaryDescriptor(
        id: "native", displayID: display, axis: .vertical, coordinate: bounds.minX + 400,
        spanStart: bounds.minY, spanEnd: bounds.maxY, beforeWindowIDs: [left], afterWindowIDs: [right]
    )
    let start = BTPoint(x: bounds.minX + 400, y: bounds.minY + 80)
    let interaction = try #require(DividerInteractionResolver.resolve(at: start, in: [boundary], hitWidth: 18, adjacencyTolerance: 6, paneGap: 0))
    let screen = try #require(NSScreen.screens.first)

    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }
    controller.drag(to: CGPoint(x: start.x - 150, y: screen.frame.maxY - start.y))
    controller.displayTick()
    controller.end()
    let leftFrame = try #require(system.windows.first { $0.id == left }?.frame)
    let rightFrame = try #require(system.windows.first { $0.id == right }?.frame)
    #expect(leftFrame.size.width == 400, "left \(leftFrame)")
    #expect(rightFrame.minX >= leftFrame.maxX - 0.5, "left \(leftFrame) right \(rightFrame)")
}

/// A live drag beside an application that stops answering keeps going: the
/// held application's ticks write nothing and roll nothing back, and once it
/// answers again the drag moves every window.
@Test(.macOSTestApplication, arguments: [false, true]) @MainActor
func aLiveDragContinuesAfterAnApplicationStopsAnsweringForAWhile(midWrite: Bool) throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let bounds = BTRect(x: -10_000, y: -10_000, width: 800, height: 600)
    let display = DisplayID(rawValue: "main")
    system.availableDisplays = [DisplaySnapshot(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    let left = WindowID(rawValue: "left"), right = WindowID(rawValue: "right")
    system.windows = [
        WindowSnapshot(id: left, processIdentifier: 1, frame: BTRect(x: bounds.minX, y: bounds.minY, width: 400, height: 600), displayID: display),
        WindowSnapshot(id: right, processIdentifier: 2, frame: BTRect(x: bounds.midX, y: bounds.minY, width: 400, height: 600), displayID: display),
    ]
    var config = BetterTileConfiguration()
    config.resizeFeedbackMode = .live
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: config)
    let boundary = BoundaryDescriptor(
        id: "native", displayID: display, axis: .vertical, coordinate: bounds.midX,
        spanStart: bounds.minY, spanEnd: bounds.maxY, beforeWindowIDs: [left], afterWindowIDs: [right]
    )
    let start = BTPoint(x: bounds.midX, y: bounds.minY + 80)
    let interaction = try #require(DividerInteractionResolver.resolve(
        at: start, in: [boundary], hitWidth: 18, adjacencyTolerance: 6, paneGap: 0
    ))
    let screen = try #require(NSScreen.screens.first)
    func drag(_ dx: Double) {
        controller.drag(to: CGPoint(x: start.x + dx, y: screen.frame.maxY - start.y))
        controller.displayTick()
    }
    controller.beginGesture(interaction: interaction, at: start)
    defer { controller.hideAndCancel() }

    // The right application stops answering: its reads fail, and every tick
    // fails before writing or, when it first stops mid-write, during it.
    if midWrite { system.failingWindowID = right } else { system.unpreparedIntermediateWindowID = right }
    system.heldWindowIDs = [right]
    drag(-40)
    drag(-60)
    #expect(controller.isDragging)
    #expect(system.windows.first { $0.id == right }?.frame.minX == bounds.midX)

    system.unpreparedIntermediateWindowID = nil
    system.failingWindowID = nil
    system.heldWindowIDs = []
    drag(-80)
    // A growing window follows a tick after its neighbour gives up room.
    drag(-80)
    #expect(controller.isDragging)
    #expect(abs((system.windows.first { $0.id == left }?.frame.size.width ?? 0) - 320) < 1)
    #expect(abs((system.windows.first { $0.id == right }?.frame.minX ?? 0) - (bounds.midX - 80)) < 1)
}

/// A refusal clock that advances 60 ms on every reading, as live ticks
/// spaced 60 ms apart would. Each tick reads it once.
@MainActor func steppingClock(step: Double = 0.06) -> () -> Double {
    var now = 0.0
    return {
        now += step
        return now
    }
}


@Test(.macOSTestApplication) @MainActor func dividerCoalescesHoverAndFlushesBeforeAPress() throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let display = DisplayID(rawValue: "main")
    let bounds = BTRect(x: -10000, y: -10000, width: 800, height: 600)
    system.availableDisplays = [.init(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    system.windows = [
        .init(id: .init(rawValue: "a-before"), processIdentifier: 1,
              frame: .init(x: -10000, y: -10000, width: 400, height: 600), displayID: display),
        .init(id: .init(rawValue: "a-after"), processIdentifier: 1,
              frame: .init(x: -9600, y: -10000, width: 400, height: 600), displayID: display)
    ]
    let ticks = ResizeDisplayLink(automatic: false)
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: .init(),
        displayTicks: ResizeDisplayLink(automatic: false), hoverTicks: ticks)
    controller.ownWindowsProvider = { [] }
    defer { controller.hideAndCancel() }
    let main = try #require(NSScreen.screens.first?.frame)
    let point = CGPoint(x: -9600, y: main.maxY + 9700)
    controller.mouseLocation = { point }
    controller.refresh(boundaries: [boundary("a", axis: .vertical, coordinate: -9600, start: -10000, end: -9400)])
    #expect(controller.visibleHandleView == nil)
    for _ in 0..<1000 { controller.queueHover(at: point) }
    #expect(controller.visibleHandleView == nil)
    // The mouse-down path must consume the latest point even before the tick.
    controller.beginHoveredGesture()
    #expect(controller.isDragging)
    ticks.fire()
    #expect(controller.isDragging)
    controller.hideAndCancel()
    controller.queueHover(at: point)
    ticks.fire()
    #expect(controller.visibleHandleView?.window?.isVisible != true)
}


@Test(.macOSTestApplication) @MainActor func distantPointerMovementDoesNotWakeDividerHover() throws {
    _ = NSApplication.shared
    let ticks = ResizeDisplayLink(automatic: false)
    let controller = DividerOverlayController(
        coordinator: WindowCoordinator(system: FakeWindowSystem()), configuration: .init(),
        displayTicks: ResizeDisplayLink(automatic: false), hoverTicks: ticks)
    defer { controller.hideAndCancel() }
    let main = try #require(NSScreen.screens.first?.frame)
    let far = CGPoint(x: -9800, y: main.maxY + 9800)
    let near = CGPoint(x: -9600, y: main.maxY + 9800)
    controller.refresh(boundaries: [
        boundary("a", axis: .vertical, coordinate: -9600, start: -10000, end: -9400),
        boundary("b", axis: .horizontal, coordinate: -9600, start: -10000, end: -9400)
    ])
    for _ in 0..<1000 { controller.queueHover(at: far) }
    #expect(!controller.isHoverPending)
    ticks.fire()
    controller.queueHover(at: near)
    #expect(controller.isHoverPending)
    controller.queueHover(at: far)
    controller.flushHover()
    #expect(controller.visibleHandleView == nil)
    #expect(!controller.isHoverPending)
    // Both axes of the junction accept its corner, outside either straight hit strip.
    controller.queueHover(at: CGPoint(x: -9584, y: main.maxY + 9584))
    #expect(controller.isHoverPending)
    controller.hideAndCancel()
    #expect(!controller.isHoverPending)

    // Rebuild for a horizontal divider alone. The old vertical strip must
    // neither wake the display link nor suppress the new horizontal one.
    controller.refresh(boundaries: [
        boundary("c", axis: .horizontal, coordinate: -9700, start: -10000, end: -9400)
    ])
    controller.queueHover(at: near)
    #expect(!controller.isHoverPending)
    controller.queueHover(at: CGPoint(x: -9800, y: main.maxY + 9700))
    #expect(controller.isHoverPending)
}

@Test(.macOSTestApplication) @MainActor func dividerTrackingExitWaitsForTheLatestHoverTick() throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let display = DisplayID(rawValue: "main")
    let bounds = BTRect(x: -10000, y: -10000, width: 800, height: 600)
    system.availableDisplays = [.init(id: display, frame: bounds, visibleFrame: bounds, isMain: true)]
    system.windows = [
        .init(id: .init(rawValue: "a-before"), processIdentifier: 1,
              frame: .init(x: -10000, y: -10000, width: 400, height: 600), displayID: display),
        .init(id: .init(rawValue: "a-after"), processIdentifier: 1,
              frame: .init(x: -9600, y: -10000, width: 400, height: 600), displayID: display)
    ]
    let ticks = ResizeDisplayLink(automatic: false)
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: .init(),
        displayTicks: ResizeDisplayLink(automatic: false), hoverTicks: ticks)
    controller.ownWindowsProvider = { [] }
    defer { controller.hideAndCancel() }
    let main = try #require(NSScreen.screens.first?.frame)
    let point = CGPoint(x: -9600, y: main.maxY + 9700)
    controller.mouseLocation = { point }
    controller.refresh(boundaries: [boundary("a", axis: .vertical, coordinate: -9600, start: -10000, end: -9400)])
    controller.queueHover(at: point)
    ticks.fire()
    let handle = try #require(controller.visibleHandleView)
    #expect(handle.window?.isVisible == true)
    controller.mouseLocation = { CGPoint(x: -12000, y: main.maxY + 12000) }
    handle.onExit?()
    #expect(handle.window?.isVisible == true)
    ticks.fire()
    #expect(handle.window?.isVisible == false)
}


@Test(.macOSTestApplication) @MainActor func dividerHoverBoundsFollowBoundaryAndWidthChanges() throws {
    _ = NSApplication.shared
    let system = FakeWindowSystem()
    let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: .init(),
        displayTicks: ResizeDisplayLink(automatic: false), hoverTicks: ResizeDisplayLink(automatic: false))
    defer { controller.hideAndCancel() }
    controller.refresh(boundaries: [boundary("a", axis: .vertical, coordinate: -10000, start: -10000, end: -9400)])
    #expect(controller.hoverBounds?.contains(.init(x: -10000, y: -9700)) == true)
    controller.refresh(boundaries: [boundary("b", axis: .vertical, coordinate: -10500, start: -10000, end: -9400)])
    #expect(controller.hoverBounds?.contains(.init(x: -10000, y: -9700)) == false)
    #expect(controller.hoverBounds?.contains(.init(x: -10500, y: -9700)) == true)
    let width = try #require(controller.hoverBounds?.size.width)
    controller.configuration.dividerThickness = 12
    #expect(try #require(controller.hoverBounds?.size.width) > width)
    controller.refresh(boundaries: [])
    #expect(controller.hoverBounds == nil)
}

@Suite(.macOSTestApplication, .serialized) @MainActor
final class ManualDividerReleaseTests {
    private let manualClock = ManualClock()
    private var globalKeyHandler: (@MainActor (UInt16) -> Void)?
    private var localKeyHandler: (@MainActor (UInt16) -> Bool)?
    private func fixture() -> FakeWindowSystem {
        let system = FakeWindowSystem()
        let bounds = BTRect(x: -10_000, y: -10_000, width: 1_000, height: 800)
        system.availableDisplays = [DisplaySnapshot(id: DisplayID(rawValue: "main"), frame: bounds, visibleFrame: bounds)]
        system.addSecondWindow()
        system.windows[0].frame = BTRect(x: bounds.minX, y: bounds.minY, width: 500, height: 800)
        system.windows[1].frame = BTRect(x: bounds.midX, y: bounds.minY, width: 500, height: 800)
        return system
    }

    private func divider(_ system: FakeWindowSystem, feedback: ResizeFeedbackMode) throws -> DividerOverlayController {
        var configuration = BetterTileConfiguration()
        configuration.resizeFeedbackMode = feedback
        let controller = DividerOverlayController(coordinator: WindowCoordinator(system: system), configuration: configuration,
            displayTicks: ResizeDisplayLink(automatic: false),
            hoverTicks: ResizeDisplayLink(automatic: false), timerClock: manualClock.clock,
            addGlobalKeyMonitor: { [self] handler in globalKeyHandler = handler; return NSObject() },
            addLocalKeyMonitor: { [self] handler in localKeyHandler = handler; return NSObject() },
            removeKeyMonitor: { _ in })
        controller.clock = { 0 }
        let bounds = system.availableDisplays[0].visibleFrame
        let boundary = BoundaryDescriptor(id: "manual", displayID: system.availableDisplays[0].id,
            axis: .vertical, coordinate: bounds.midX, spanStart: bounds.minY, spanEnd: bounds.maxY,
            beforeWindowIDs: [system.windows[0].id], afterWindowIDs: [system.windows[1].id])
        let point = BTPoint(x: bounds.midX, y: bounds.midY)
        let interaction = try #require(DividerInteractionResolver.resolve(at: point, in: [boundary],
            hitWidth: 18, adjacencyTolerance: 6))
        controller.beginGesture(interaction: interaction, at: point)
        try #require(controller.isDragging)
        return controller
    }

    private func point(_ delta: Double) throws -> CGPoint {
        CGPoint(x: -9_500 + delta, y: try #require(NSScreen.screens.first).frame.maxY + 9_600)
    }

    @Test(arguments: [ResizeFeedbackMode.live, .ghost])
    func dividerReleaseWithoutATickUsesFinalPointer(feedback: ResizeFeedbackMode) throws {
        let system = fixture()
        let controller = try divider(system, feedback: feedback)
        defer { controller.hideAndCancel() }
        controller.drag(to: try point(40))
        controller.end(at: try point(125))
        #expect(system.windows[0].frame.size.width == 625)
        #expect(system.windows[1].frame.size.width == 375)
        #expect(system.windows[0].frame.maxX == system.windows[1].frame.minX)
    }

    @Test(arguments: [ResizeFeedbackMode.live, .ghost])
    func dividerCancelAfterReversingRestoresBothWindows(feedback: ResizeFeedbackMode) throws {
        let system = fixture()
        let baseline = system.windows.map(\.frame)
        let controller = try divider(system, feedback: feedback)
        defer { controller.hideAndCancel() }
        controller.drag(to: try point(130))
        controller.displayTick()
        controller.drag(to: try point(-80))
        controller.displayTick()
        controller.cancelActiveGesture()
        #expect(system.windows.map(\.frame) == baseline)
        #expect(!controller.isDragging)
    }

    @Test(arguments: [ResizeFeedbackMode.live, .ghost])
    func dividerMinimumClampCanReverseWithoutASecondGesture(feedback: ResizeFeedbackMode) throws {
        let system = fixture()
        system.windows[1].constraints.minimumSize = BTSize(width: 450, height: 100)
        let controller = try divider(system, feedback: feedback)
        defer { controller.hideAndCancel() }
        controller.drag(to: try point(200))
        controller.displayTick()
        #expect(controller.dragLimit.isLimited)
        controller.drag(to: try point(-100))
        controller.displayTick()
        controller.end()
        #expect(system.windows[0].frame.size.width == 400)
        #expect(system.windows[1].frame.size.width == 600)
    }

    @Test func linkedResizeReleaseAppliesAReversedEdgeWithoutADisplayTick() {
        let system = fixture()
        var configuration = BetterTileConfiguration()
        configuration.linkedResizeEnabled = true
        let ticks = ResizeDisplayLink(automatic: false)
        let controller = LinkedResizeController(coordinator: WindowCoordinator(system: system),
            configuration: configuration, displayTicks: ticks)
        defer { controller.stop() }
        controller.isEnabledForDisplay = { _ in true }
        controller.setUsesSharedGestureEvents(true)
        func send(_ kind: GlobalGestureEventKind) {
            controller.handleSharedGestureEvent(GlobalGestureEvent(kind: kind,
                position: BTPoint(x: -9_500, y: -9_600), button: 0, modifiers: [], timestamp: 1))
        }
        send(.leftMouseDown)
        // Admit the gesture while the original shared boundary is observable.
        send(.leftMouseDragged)
        system.windows[0].frame.size.width = 560
        send(.leftMouseDragged)
        system.windows[0].frame.size.width = 430
        send(.leftMouseDragged)
        send(.leftMouseUp)
        #expect(system.windows[1].frame == BTRect(x: -9_570, y: -10_000, width: 570, height: 800))
    }

    @Test(arguments: [ResizeFeedbackMode.live, .ghost])
    func steppedWidthApplicationLandsNearDividerWithoutOverlap(feedback: ResizeFeedbackMode) throws {
        let system = fixture()
        system.roundsSizesAndReportsReadback = true
        // A cell-based application chooses the next smaller supported width.
        system.writeReadbackHandler = { id, requested, _, _ in
            guard let index = system.windows.firstIndex(where: { $0.id == id }) else { return }
            system.windows[index].frame.size.width = (requested.size.width / 10).rounded(.down) * 10
        }
        defer { system.writeReadbackHandler = nil }
        let controller = try divider(system, feedback: feedback)
        defer { controller.hideAndCancel() }
        controller.drag(to: try point(125))
        controller.displayTick()
        controller.end()
        #expect(system.windows[0].frame.size.width == 620)
        #expect(system.windows[1].frame.size.width == 370)
        #expect(system.windows[0].frame.maxX <= system.windows[1].frame.minX)
        let targets = [system.windows[0].id: BTRect(x: -10_000, y: -10_000, width: 625, height: 800),
                       system.windows[1].id: BTRect(x: -9_375, y: -10_000, width: 375, height: 800)]
        #expect(controller.windowsHaveLanded(targets, baseline: [:]))
        #expect(controller.releaseVerificationTask == nil)
    }
}

@Test func liveResizePacesOnlyHighRefreshDisplays() {
    for (maximum, expected) in [(0, 60), (48, 48), (60, 60), (90, 90), (120, 120), (165, 120)] {
        var cadence = LiveResizeCadence(displayMaximum: maximum)
        for _ in 0..<120 { cadence.observe(seconds: 0.003) }
        #expect(cadence.preferred == expected)
        cadence.observe(seconds: 0.012)
        cadence.observe(seconds: 0.012)
        #expect(cadence.preferred == min(expected, 60))
        for _ in 0..<120 { cadence.observe(seconds: 0.003) }
        #expect(cadence.preferred == min(expected, 60))
    }
    for work in [[0.008, 0.008], [0.012, 0.003]] {
        var cadence = LiveResizeCadence(displayMaximum: 120)
        for seconds in work { cadence.observe(seconds: seconds) }
        #expect(cadence.preferred == 60)
    }
    var variable = LiveResizeCadence(displayMaximum: 144)
    for _ in 0..<12 { variable.observe(seconds: 0.009, interval: 1.0 / 72) }
    #expect(variable.preferred == 120)
    variable.observe(seconds: 0.002, readbackLag: true)
    variable.observe(seconds: 0.002, readbackLag: nil)
    #expect(variable.preferred == 120)
    variable.observe(seconds: 0.002, readbackLag: true)
    #expect(variable.preferred == 60)
    var stalled = LiveResizeCadence(displayMaximum: 120)
    stalled.observe(seconds: 0.080)
    #expect(stalled.preferred == 60)
}
