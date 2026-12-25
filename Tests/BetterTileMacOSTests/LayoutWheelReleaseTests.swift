// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import AppKit
import BetterTileTestSupport
import Metal
import Testing
@testable import BetterTileCore
@testable import BetterTileMacOS

@MainActor @Suite(.macOSTestApplication, .serialized) struct LayoutWheelReleaseTests {
    private final class Made { weak var adapter: LayoutWheelLiquidAdapter?; weak var panel: NSPanel?; var count = 0 }

    private let made = Made()
    private let clock = ManualClock()

    private func makeController() -> LayoutWheelController {
        let made = made
        return LayoutWheelController(
            configuration: .init(), presenter: nil,
            makePresenter: {
                let adapter = LayoutWheelLiquidAdapter()
                made.adapter = adapter; made.panel = adapter.renderer.panelForTesting; made.count += 1
                return adapter
            },
            pointerProvider: { .init(x: 800, y: 500) }, addGlobalMonitor: { _, _ in NSObject() },
            addLocalMonitor: { _, _ in NSObject() }, removeMonitor: { _ in }, idle: IdleRelease(clock: clock.clock))
    }

    /// The pipeline is shared, and a test of another suite can hold it while that test waits. Check
    /// its release only when nothing else holds it, and only before the first `await`. This does not
    /// call the release that the tests check.
    private func nothingElseDraws() -> Bool {
        weak let used = LayoutWheelLiquidPipeline.shared
        LayoutWheelLiquidPipeline.shared = nil
        LayoutWheelLiquidPipeline.shared = used
        return used == nil
    }

    private func hold(_ controller: LayoutWheelController) { controller.handleModifiers([.control, .option, .shift]) }

    @Test(.liquidPipeline, arguments: ["off", "no trigger", "off while held"])
    func turningTheWheelOffFreesItsPanelAndPipeline(how: String) async throws {
        let isAlone = nothingElseDraws()
        let controller = makeController()
        controller.start()
        defer { controller.stop() }
        weak var pipeline = LayoutWheelLiquidPipeline.current
        autoreleasepool {
            hold(controller)
            #expect(made.adapter?.renderer.atlasForTesting != nil)
            if how != "off while held" { controller.cancelPendingActivation() }
            if how == "no trigger" {
                controller.configuration.layoutWheel.triggers.keyboardEnabled = false
                controller.configuration.layoutWheel.triggers.mouse = .off
            } else {
                controller.configuration.layoutWheel.isEnabled = false
            }
        }
        #expect(made.adapter == nil && !controller.isPendingActivation)
        if isAlone { #expect(pipeline == nil && LayoutWheelLiquidPipeline.current == nil) }
        // AppKit can hold on to a closed panel until the run loop turns.
        #expect(await waitUntil { made.panel == nil })

        controller.handleModifiers([])
        controller.configuration = .init()
        #expect(made.count == 2 && LayoutWheelLiquidPipeline.current != nil)
        hold(controller)
        #expect(made.adapter?.renderer.atlasForTesting != nil)
    }

    @Test(.liquidPipeline) func aSettingsPreviewKeepsThePipelineUntilItCloses() throws {
        let isAlone = nothingElseDraws()
        let controller = makeController()
        controller.start()
        defer { controller.stop() }
        var preview: LayoutWheelLiquidPresenter? = LayoutWheelLiquidPresenter()
        let content = LayoutWheelLiquidDefaults.content(configuration: .init())
        #expect(preview?.prepareToOpen(content) == true)
        weak var pipeline = LayoutWheelLiquidPipeline.current
        autoreleasepool { controller.configuration.layoutWheel.isEnabled = false }
        #expect(pipeline != nil && LayoutWheelLiquidPipeline.current === pipeline)
        #expect(preview?.prepareToOpen(content) == true)
        autoreleasepool { preview = nil }
        LayoutWheelLiquidPresenter.releaseUnusedPipeline()
        if isAlone { #expect(pipeline == nil && LayoutWheelLiquidPipeline.current == nil) }
    }

    /// A middle click opens the wheel at once, so only what is quick to make again goes.
    @Test(.liquidPipeline) func anUnusedWheelFreesItsSurfacesOnceAndKeepsItsIcons() async throws {
        let controller = makeController()
        controller.start()
        defer { controller.stop() }
        #expect(clock.pendingSleepCount == 0, "Nothing waits before the first use")
        hold(controller)
        controller.cancelPendingActivation()
        let renderer = try #require(made.adapter?.renderer)
        let atlas = try #require(renderer.atlasForTesting)
        #expect(renderer.metalLayerForTesting != nil)
        await clock.waitForSleepers(count: 1)
        clock.advance(by: .seconds(59))
        await Task.yield()
        #expect(renderer.metalLayerForTesting != nil)

        // Another hold starts the wait again.
        controller.handleModifiers([])
        hold(controller)
        #expect(controller.isPendingActivation)
        clock.advance(by: .seconds(5))
        for _ in 0..<20 { await Task.yield() }
        #expect(renderer.metalLayerForTesting != nil, "A held wheel keeps what it draws")
        controller.cancelPendingActivation()
        await clock.waitForSleepers(count: 1)
        clock.advance(by: .seconds(60))
        for _ in 0..<200 where renderer.metalLayerForTesting != nil { await Task.yield() }
        #expect(renderer.metalLayerForTesting == nil)
        #expect(renderer.atlasForTesting === atlas)
        #expect(made.count == 1)
        #expect(clock.pendingSleepCount == 0, "Nothing repeats at rest")

        controller.handleModifiers([])
        hold(controller)
        #expect(renderer.metalLayerForTesting != nil && renderer.atlasForTesting === atlas)
    }
}
