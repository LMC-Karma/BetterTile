import AppKit
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileCore

/// Leave space for Dock changes the work area, so Bento tiles into the
/// smaller area at once and gets the space back when it is turned off.
@Test(.appTestApplication) @MainActor func leaveSpaceForDockRetilesBentoBothWays() async throws {
    _ = NSApplication.shared
    let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
    system.windows[0].frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    system.windows.append(WindowSnapshot(
        id: WindowID(rawValue: "peer"), processIdentifier: 43,
        frame: BTRect(x: 500, y: 0, width: 500, height: 800), displayID: system.mainDisplay.id
    ))
    let model = makeModel(system: system)
    defer { model.shutdown() }
    model.setActiveMode(.bento)
    // Bento adopts the two panes as they are.
    await system.advance(by: .milliseconds(300))

    model.updateConfiguration { $0.leavesSpaceForDock = true }
    #expect(system.leavesSpaceForDock)
    #expect(await system.waitFor { system.windows.allSatisfy { $0.frame.maxY == 720 } }, "\(system.windows.map(\.frame))")

    // Turn it off at human speed, once the work-area settlement stops sampling.
    var samples = -1
    for _ in 0..<20 where samples != system.cachedRefreshCount {
        samples = system.cachedRefreshCount
        await system.advance(by: .milliseconds(150))
    }
    model.updateConfiguration { $0.leavesSpaceForDock = false }
    #expect(await system.waitFor { system.windows.allSatisfy { $0.frame.maxY == 800 } }, "\(system.windows.map(\.frame))")
}
