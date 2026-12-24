import AppKit
import Metal
import BetterTileTestSupport
import Testing
#if !BETTERTILE_TEST_HOOKS
#error("Tests require BETTERTILE_TEST_HOOKS. Use Tools/test.sh LOG --release for Release tests.")
#endif
@_spi(LiquidWheelPrototype) @testable import BetterTileCore
@_spi(LiquidWheelPrototype) @testable import BetterTileMacOS

/// Failure paths of the liquid renderer: each one either keeps a complete
/// wheel or hands the gesture to the panel fallback.
@MainActor @Suite(.macOSTestApplication, .serialized) struct LayoutWheelLiquidFailureTests {
    private let content = LayoutWheelLiquidContent(configuration: .init(style: .grouped), levelCount: .two)

    @Test func atlasAllocationFailureUsesThePanelFallbackWithItsGeometry() throws {
        try #require(MTLCreateSystemDefaultDevice() != nil)
        let renderer = LayoutWheelLiquidPresenter(clock: WheelTestClock())
        renderer.makeAtlas = { _, _, _ in nil }
        let adapter = LayoutWheelLiquidAdapter(renderer: renderer)
        let configuration = LayoutWheelConfiguration(style: .grouped, levelCount: .two)
        adapter.prepareToOpen(configuration: configuration, appearance: .init())
        // The controller places and hit-tests with the panel metrics from here on.
        #expect(!adapter.usesLiquidGeometry)
        let center = BTPoint(x: -20_000, y: -20_000)
        adapter.open(.init(configuration: configuration,
                           placement: .init(anchor: center, center: center,
                                            diameter: LayoutWheelMetrics.grouped.groupedPresentationDiameter),
                           selection: nil, unavailableCommands: []))
        #expect(!renderer.isOpen && !renderer.isVisible)
        adapter.close()
    }

    // MARK: An open wheel whose atlas cannot be rebuilt

    private func catalogConfiguration(browsing: Bool = false) -> LayoutWheelConfiguration {
        var configuration = LayoutWheelConfiguration(style: .grouped, levelCount: .two)
        configuration.savedLayouts = [.init(file: "a.json", name: "Alpha"), .init(file: "b.json", name: "Beta")]
        configuration.browsingSavedLayouts = browsing
        return configuration
    }

    /// An open wheel with a complete atlas, and a counter of how often it was lost.
    private func openWheel(_ content: LayoutWheelLiquidContent) throws
        -> (presenter: LayoutWheelLiquidPresenter, lost: Counter) {
        try #require(MTLCreateSystemDefaultDevice() != nil)
        let presenter = LayoutWheelLiquidPresenter(clock: WheelTestClock())
        presenter.dark = true
        let lost = Counter()
        presenter.onOpenWheelLost = { lost.value += 1 }
        #expect(presenter.open(content, center: .init(x: -20_000, y: -20_000)))
        #expect(presenter.isOpen && presenter.atlasForTesting != nil)
        return (presenter, lost)
    }

    private final class Counter { var value = 0 }

    @Test(.liquidPipeline) func failedCatalogRebuildClosesTheOpenWheel() throws {
        let parent = LayoutWheelLiquidDefaults.content(configuration: catalogConfiguration())
        let catalog = LayoutWheelLiquidDefaults.content(configuration: catalogConfiguration(browsing: true))
        let (presenter, lost) = try openWheel(parent)
        defer { presenter.close() }
        presenter.makeAtlas = { _, _, _ in nil }
        // The old atlas keys name positions, not commands. Its icons would
        // stand for Saved Layouts the user did not choose.
        presenter.update(catalog, state: .init())
        #expect(lost.value == 1)
        #expect(!presenter.isOpen && !presenter.isVisible)
        #expect(presenter.atlasForTesting == nil)
    }

    // MARK: A single icon that cannot be drawn

    @Test func oneMissingIconUsesThePanelFallback() throws {
        try #require(MTLCreateSystemDefaultDevice() != nil)
        let renderer = LayoutWheelLiquidPresenter(clock: WheelTestClock())
        renderer.imageFailure = { $0 == .option(0, 0) }
        let adapter = LayoutWheelLiquidAdapter(renderer: renderer)
        adapter.prepareToOpen(configuration: .init(style: .grouped, levelCount: .two), appearance: .init())
        #expect(!adapter.usesLiquidGeometry)
    }

    // MARK: The controller ends the gesture

    @Test(.liquidPipeline) func lostWheelEndsTheGestureWithoutACommand() throws {
        try #require(MTLCreateSystemDefaultDevice() != nil)
        let renderer = LayoutWheelLiquidPresenter(clock: WheelTestClock())
        renderer.dark = true
        let adapter = LayoutWheelLiquidAdapter(renderer: renderer)
        let configuration = catalogConfiguration()
        let content = LayoutWheelLiquidDefaults.content(configuration: configuration)
        let target = LayoutWheelTarget(windowID: .init(rawValue: "fixture"), displayID: .init(rawValue: "display"),
                                      visibleFrame: .init(x: -30_000, y: -30_000, width: 1600, height: 1000))
        var pointer = BTPoint(x: -29_200, y: -29_500)
        let time = MainActorBox(0.0)
        let controller = LayoutWheelController(
            configuration: .init(layoutWheel: .init(style: .grouped, levelCount: .two)), presenter: adapter,
            now: { time.value }, pointerProvider: { pointer }, addGlobalMonitor: { _, _ in NSObject() },
            addLocalMonitor: { _, _ in NSObject() }, removeMonitor: { _ in })
        controller.savedLayouts = configuration.savedLayouts
        controller.captureHandler = { _ in target }
        controller.previewHandler = { _, _ in .ready(placements: []) }
        var commits: [LayoutWheelCommand] = []
        controller.commitHandler = { command, _ in commits.append(command) }
        controller.start()
        defer { controller.stop() }
        controller.handleModifiers([.control, .option, .shift])
        controller.handleActivationDeadline(generation: 1)
        #expect(renderer.isOpen)
        // The visible frame leaves room, so the wheel opens centred on the pointer.
        let center = pointer
        let sector = LayoutWheelSector.bottomLeft
        let layout = try #require(content.submenuLayout)
        let angle = content.layout.slotAngle(sector.rawValue)
        let radius = content.layout.iconRadii.last!
        func move(_ vector: BTPoint) {
            pointer = .init(x: center.x + vector.x, y: center.y + vector.y)
            controller.handlePointer(pointer)
        }
        move(.init(x: cos(angle) * radius, y: sin(angle) * radius))
        time.value += 0.21
        controller.handleFanDeadline()
        var attempts = 0
        renderer.makeAtlas = { _, _, _ in attempts += 1; return nil }
        let count = configuration.group(at: sector).options.count
        // The last option is the Saved Layouts entry; entering it swaps the children.
        move(layout.positions(sector: sector, count: count)[count - 1])
        #expect(attempts == 1)
        #expect(!controller.isOpen && !renderer.isOpen)
        controller.handleModifiers([])
        #expect(commits.isEmpty)
    }

    // MARK: The embedded Settings preview

}
