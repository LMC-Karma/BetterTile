// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

extension SavedLayoutGatheringTests {
    /// The confirmation shows few lines without scrolling. What will happen comes before what may happen.
    @Test func theConfirmationListsCertainMovesBeforeConditionalOnes() async throws {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true)
        defer { world.close() }
        world.add("Pages", on: 5)
        world.add("Mail", on: 5)
        await world.tour()
        world.launcher.quit = ["com.example.Notes"]
        let applier = try #require(world.model.savedLayoutApplier)
        let read = applier.snapshot
        applier.snapshot = { [unowned world] in var state = try read(); state.knownWindows = world.system.windows; return state }
        await applier.prepareAppGroups()
        let desktop = try #require(world.model.shownDesktop(on: world.screen.id))
        let preview = try applier.preview(DesktopWorld.columns("Pages|Mail", "Notes"), displayID: world.screen.id, reviewing: desktop)
        let lines = preview.confirmationDetails(screenName: { _ in "Laptop" })
        #expect(lines == ["Opens Notes.", "Pages will move from Laptop.",
                          "If needed, Mail may move from Laptop or open a window."], "\(lines)")
        #expect(preview.steps.last == "If needed, Mail may move from another display or open a window.")
        let approval = try #require(preview.reviewForApply(endingFocus: false))
        #expect(approval.gatheringApps?.contains("com.example.mail") == true)
        #expect(approval.bringingApps?.contains("com.example.mail") == true)
    }
}
