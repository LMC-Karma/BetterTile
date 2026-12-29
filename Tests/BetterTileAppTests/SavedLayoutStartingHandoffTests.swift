import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@Suite(.appTestApplication, .settingsUI, .serialized) @MainActor
struct SavedLayoutStartingHandoffTests {

    @Test(arguments: [false, true])
    func outsideApplyFollowsAFastSettingsStartupAndKeepsItsUndo(wheel: Bool) async throws {
        let f = try SavedLayoutActionFixture(); defer { f.close() }
        let applier = try #require(f.model.savedLayoutApplier)
        let session = SavedLayoutApplySession(applier: applier)
        let before = f.system.windows
        let originalFinish = applier.didFinish
        defer { applier.didFinish = originalFinish }
        var attempted = false
        var accepted: Bool?
        let wheelTarget = try #require(f.model.captureLayoutWheelTarget())
        var originalRun: Date?
        var writesAtFinish: [WindowID: Int]?
        applier.didFinish = {
            originalFinish()
            guard !attempted, session.isStarting else { return }
            attempted = true
            originalRun = applier.lastRun?.date
            writesAtFinish = f.system.frameWriteCounts
            if wheel {
                f.model.performLayoutWheel(.savedLayout(file: f.url.lastPathComponent, name: f.document.name), for: wheelTarget)
            } else {
                accepted = f.model.applySavedLayoutAction(f.url.lastPathComponent)
            }
        }
        session.apply(document: f.document, displayID: f.other.id)
        try await waitForSavedLayoutState("The Apply tasks did not finish startup.") {
            attempted && !session.isStarting && !applier.isBusy && applier.lastRun?.date != originalRun
        }
        #expect(attempted)
        if !wheel { #expect(accepted == true) }
        #expect(f.model.statusMessage == nil && f.model.savedLayoutActions.message == nil)
        #expect(applier.lastRun?.presentation.title.contains("already arranged") == true)
        #expect(f.system.frameWriteCounts == writesAtFinish)
        #expect(applier.canUndo)
        applier.startUndo(displayID: f.other.id)
        try await waitForSavedLayoutState("Undo did not restore the original windows.") {
            !applier.isBusy && !applier.canUndo
        }
        #expect(f.system.windows.map(\.id) == before.map(\.id))
        #expect(f.system.windows.map(\.frame) == before.map(\.frame))
        #expect(f.system.windows.map(\.displayID) == before.map(\.displayID))
    }
}
