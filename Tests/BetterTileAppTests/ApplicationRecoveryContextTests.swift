import AppKit
import BetterTileCore
import BetterTileMacOS
import Foundation
import Testing
@testable import BetterTileApp

@Suite(.appTestApplication, .serialized) @MainActor
struct ApplicationRecoveryContextTests {
    private func retained(_ model: BetterTileModel) -> [WindowID: Int32] {
        Mirror(reflecting: model).children.first { $0.label?.hasSuffix("applicationRecoveryFrameEventPIDs") == true }?.value as? [WindowID: Int32] ?? [:]
    }
    private func store(_ model: BetterTileModel) -> LayoutSessionStore? {
        Mirror(reflecting: model).children.first { $0.label?.hasSuffix("sessionStore") == true }?.value as? LayoutSessionStore
    }

    private func prepareCapability(native: Bool, frameEvent: Bool = true, sibling: Bool = false) async throws -> (FakeAppWindowSystem, BetterTileModel, NativeDesktopObservation) {
        _ = NSApplication.shared
        let system = makeManualWindowSystem()
        system.applicationHoldDuration = 60
        system.cachedSnapshotsAvailable = false
        let display = system.mainDisplay.id
        let held = WindowID(rawValue: "held")
        system.windows.append(WindowSnapshot(id: held, processIdentifier: 43,
            frame: BTRect(x: 0, y: 0, width: 500, height: 800), displayID: display))
        if sibling {
            system.windows.append(WindowSnapshot(id: WindowID(rawValue: "sibling"), processIdentifier: 43,
                frame: BTRect(x: 200, y: 100, width: 400, height: 300), displayID: display))
        }
        let observation = NativeDesktopObservation(currentSpaceByDisplay: [display: NativeSpaceID(rawValue: 1)],
            knownSpacesByDisplay: [display: [NativeSpaceID(rawValue: 1)]],
            windowMembership: Dictionary(uniqueKeysWithValues: system.windows.map { ($0.id, [NativeSpaceID(rawValue: 1)]) }))
        system.desktopObservation = native ? observation : nil
        system.unresponsiveProcessIDs = [43]
        let model = makeModel(system: system)
        model.primaryButtonIsPressed = { false }
        model.configuration.defaultLayoutMode = .bento
        model.setActiveMode(.bento)
        try #require(await system.waitFor { model.settlementTasks.isEmpty })
        if frameEvent {
            system.eventHandler?(WindowSystemEvent(kind: .resized, windowID: held, processIdentifier: 43))
            await system.joinWindowEvent(on: model)
            try #require(retained(model) == [held: 43])
        }
        system.unresponsiveProcessIDs.removeAll()
        system.applicationHoldsUntil[43] = system.uptime - 1
        return (system, model, observation)
    }

    private func expectQuiet(_ system: FakeAppWindowSystem) async throws {
        let writes = system.frameWriteCounts, probes = system.probeRequests, sweeps = system.completeSweepCount
        await system.advance(by: .milliseconds(850))
        #expect(system.frameWriteCounts == writes)
        #expect(system.probeRequests == probes)
        #expect(system.completeSweepCount == sweeps)
    }

    @Test(arguments: [false, true], [false, true])
    func capabilityInvalidationDuringPreflight(native: Bool, oscillating: Bool) async throws {
        let (system, model, observation) = try await prepareCapability(native: native)
        defer { model.shutdown() }
        let held = WindowID(rawValue: "held")
        let writes = system.frameWriteCounts, probes = system.probeRequests
        var invalidations = 0
        var invalidatedSweeps: Set<Int> = []
        system.onWindowSnapshots = { [weak system] in
            guard let system, oscillating || invalidations == 0,
                  invalidatedSweeps.insert(system.completeSweepCount).inserted else { return }
            invalidations += 1
            system.desktopObservation = system.desktopObservation == nil ? observation : nil
        }
        model.handleApplicationTopologyChange()
        #expect(invalidations > 0)
        #expect(system.frameWriteCounts == writes, "Preflight cannot dispatch under a changed observation capability")
        #expect(system.probeRequests == probes)
        #expect(retained(model) == [held: 43])
        await system.joinWindowEvent(on: model)
        try #require(await system.waitFor { model.settlementTasks.isEmpty })
        // Each explicit reconciliation sees the opposite capability during preflight.
        try await expectQuiet(system)
        if oscillating {
            for _ in 0..<3 {
                model.watchdog()
                await system.joinWindowEvent(on: model)
                #expect(system.frameWriteCounts == writes)
                #expect(system.probeRequests == probes)
                #expect(retained(model) == [held: 43])
                try await expectQuiet(system)
            }
            #expect(invalidations == 4)
        }
        system.onWindowSnapshots = nil
        system.windows[1].frame = BTRect(x: 0, y: 0, width: 1000, height: 400)
        model.watchdog()
        await system.joinWindowEvent(on: model)
        try #require(await system.waitFor { model.settlementTasks.isEmpty })
        print("RECOVERY_CONTEXT_PREFLIGHT native=\(native) oscillating=\(oscillating) invalidations=\(invalidations) writes=\(system.frameWriteCounts) probes=\(system.probeRequests) sweeps=\(system.completeSweepCount) frames=\(system.windows.map { ($0.id, $0.frame) }) retained=\(retained(model))")
        #expect(system.windows[1].frame == BTRect(x: 0, y: 0, width: 1000, height: 400))
        #expect(retained(model).isEmpty)
        #expect(system.probeRequests.isEmpty)
        try await expectQuiet(system)
    }

}
