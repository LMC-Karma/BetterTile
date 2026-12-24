import AppKit
import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp

@Suite(.appTestApplication, .serialized) @MainActor
struct ApplicationRecoveryClassificationTests {
    private func retained(_ model: BetterTileModel) -> [WindowID: Int32] {
        Mirror(reflecting: model).children.first { $0.label?.hasSuffix("applicationRecoveryFrameEventPIDs") == true }?.value as? [WindowID: Int32] ?? [:]
    }
    @Test(arguments: [(false, false, false), (false, false, true), (true, false, false),
                      (true, false, true), (true, true, false), (true, true, true)])
    func returningSnapWithOneRejectedWrite(reject: Bool, changesLatestFrame: Bool, unrelatedCallback: Bool) async throws {
        _ = NSApplication.shared
        let system = makeManualWindowSystem()
        system.applicationHoldDuration = 60
        system.cachedSnapshotsAvailable = false
        let held = WindowID(rawValue: "held")
        system.windows.append(WindowSnapshot(id: held, processIdentifier: 43,
            frame: BTRect(x: 300, y: 200, width: 600, height: 400), displayID: system.mainDisplay.id))
        system.unresponsiveProcessIDs = [43]
        let model = makeModel(system: system)
        defer { model.shutdown() }
        model.primaryButtonIsPressed = { false }
        model.setActiveMode(.bento)
        let snap = BTRect(x: 0, y: 0, width: 500, height: 800)
        system.windows[1].frame = snap
        system.eventHandler?(WindowSystemEvent(kind: .resized, windowID: held, processIdentifier: 43))
        await system.joinWindowEvent(on: model)
        try #require(retained(model) == [held: 43])
        if reject { system.failedFrameWriteNumbers[held] = [1] }
        system.unresponsiveProcessIDs.removeAll()
        system.applicationHoldsUntil[43] = system.uptime - 1
        model.watchdog()
        if reject {
            #expect(system.windows[1].frame == snap)
            #expect(system.frameWriteCounts == [system.windows[0].id: 1, held: 1])
            #expect(system.probeRequests.isEmpty)
            #expect(retained(model) == [held: 43])
        }
        if changesLatestFrame {
            system.windows[1].frame = BTRect(x: 0, y: 0, width: 1000, height: 400)
        }
        if unrelatedCallback {
            system.cachedSnapshotsAvailable = true
            system.eventHandler?(WindowSystemEvent(kind: .resized, windowID: system.windows[0].id, processIdentifier: 42))
        }
        await system.joinWindowEvent(on: model)
        try #require(await system.waitFor { model.settlementTasks.isEmpty })
        model.watchdog()
        await system.joinWindowEvent(on: model)
        try #require(await system.waitFor { model.settlementTasks.isEmpty })
        let expected = changesLatestFrame ? BTRect(x: 0, y: 0, width: 1000, height: 400)
            : BTRect(x: 0, y: 0, width: 500, height: 800)
        #expect(system.windows[1].frame == expected)
        #expect(system.probeRequests.isEmpty)
        #expect(retained(model).isEmpty)
        // Manual's sweep before Adaptive no longer places the lone eligible window, so it writes once less.
        #expect(system.frameWriteCounts == [system.windows[0].id: 2,
                                           held: reject || changesLatestFrame ? 3 : 2])
    }

}
