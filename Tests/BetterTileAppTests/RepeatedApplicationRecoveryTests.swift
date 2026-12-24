import AppKit
import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp

@Suite(.appTestApplication, .serialized) @MainActor
struct RepeatedApplicationRecoveryTests {
    /// A frame-only inventory, or its trailing divider inventory, can release
    /// a hold without reconciling arrivals in that pass.
    @Test(arguments: [false, true], [false, true])
    func heldReturnDuringFrameOnlyReadIsReconciled(cached: Bool, native: Bool) async throws {
        _ = NSApplication.shared
        let system = makeManualWindowSystem()
        let returning = WindowSnapshot(id: WindowID(rawValue: "returning"), processIdentifier: 43,
            frame: BTRect(x: 300, y: 200, width: 600, height: 400), displayID: system.mainDisplay.id)
        system.windows.append(returning)
        if native {
            let space = NativeSpaceID(rawValue: 1)
            system.desktopObservation = NativeDesktopObservation(
                currentSpaceByDisplay: [system.mainDisplay.id: space],
                knownSpacesByDisplay: [system.mainDisplay.id: [space]],
                windowMembership: Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, [space]) }))
        }
        var now = system.uptime
        system.applicationHoldUptime = { now }
        system.applicationHoldDuration = 60
        system.unresponsiveProcessIDs = [returning.processIdentifier]
        let model = makeModel(system: system)
        defer { model.shutdown() }
        model.configuration.defaultLayoutMode = .manual
        model.configuration.singleWindowPlacement = .maximize
        model.setActiveMode(.bento)
        try #require(system.applicationHoldsUntil[43] != nil)
        try #require(model.settlementTasks.isEmpty)
        // The last complete inventory omitted the held window. A targeted
        // refresh of A must not invent a readable cached B.
        system.cachedSnapshotsAvailable = cached
        system.cachedVisibilityOmittedIDs = [returning.id]
        system.unresponsiveProcessIDs.removeAll()
        system.onVisibleWindowSweep = { _ in now += 61 }
        system.windows[0].frame.origin.x += 10
        system.eventHandler?(WindowSystemEvent(kind: .moved, windowID: system.windows[0].id,
            processIdentifier: system.windows[0].processIdentifier))
        model.processPendingWindowEvents()
        system.onVisibleWindowSweep = nil
        system.cachedVisibilityOmittedIDs.removeAll()
        try #require(system.applicationHoldsUntil[43] == nil, "The frame-only inventory released the hold")
        #expect(await system.waitFor(timeout: .seconds(1)) { system.windows[1].frame != returning.frame },
            """
            A frame-only hold release must queue reconciliation without another event. \
            cached=\(cached), native=\(native), hold=\(String(describing: system.applicationHoldsUntil[43])), \
            B=\(system.windows[1].frame), settlementTasks=\(model.settlementTasks.count), \
            sweeps=\(system.completeSweepCount)
            """)
        try #require(await system.waitFor { model.settlementTasks.isEmpty })
        #expect(BentoLayoutVerifier.overlappingWindowIDs(
            Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, $0.frame) })).isEmpty)
    }

}
