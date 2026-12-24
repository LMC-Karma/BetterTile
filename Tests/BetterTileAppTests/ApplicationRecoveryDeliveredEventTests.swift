import AppKit
import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp

@Suite(.appTestApplication, .serialized) @MainActor
struct ApplicationRecoveryDeliveredEventTests {

    @Test(arguments: [false, true])
    func heldFrameEventsRetireOnDestructionOrProcessExit(processExited: Bool) async throws {
        _ = NSApplication.shared
        let system = makeManualWindowSystem()
        system.applicationHoldDuration = 60
        let held = WindowSnapshot(id: WindowID(rawValue: "held"), processIdentifier: 43,
            frame: BTRect(x: 300, y: 200, width: 600, height: 400), displayID: system.mainDisplay.id)
        system.windows.append(held)
        // Destruction must retire the event even when another window keeps this PID held.
        var sibling = held
        sibling.id = WindowID(rawValue: "held-sibling")
        system.windows.append(sibling)
        system.unresponsiveProcessIDs = [43]
        let model = makeModel(system: system)
        defer { model.shutdown() }
        model.setActiveMode(.bento)
        system.cachedSnapshotsAvailable = false
        system.eventHandler?(WindowSystemEvent(kind: .resized, windowID: held.id, processIdentifier: 43))
        await system.joinWindowEvent(on: model)

        if processExited {
            let terminated = system.windows.filter { $0.processIdentifier == 43 }
            system.windows.removeAll { $0.processIdentifier == 43 }
            // Match the adapter's termination path; hold release alone also
            // happens when live windows remain off screen.
            for window in terminated {
                system.eventHandler?(WindowSystemEvent(kind: .destroyed,
                    windowID: window.id, processIdentifier: 43))
            }
            model.watchdog()
        } else {
            system.windows.removeAll { $0.id == held.id }
            system.eventHandler?(WindowSystemEvent(kind: .destroyed, windowID: held.id, processIdentifier: 43))
            await system.joinWindowEvent(on: model)
        }

        let remaining = system.windows[0]
        // Consume the exit's remaining pending batch, then verify later callbacks
        // never refresh or requeue the retired window's frame event.
        system.eventHandler?(WindowSystemEvent(kind: .resized, windowID: remaining.id, processIdentifier: 42))
        await system.joinWindowEvent(on: model)
        system.cachedSnapshotsAvailable = true
        system.eventHandler?(WindowSystemEvent(kind: .resized, windowID: remaining.id, processIdentifier: 42))
        await system.joinWindowEvent(on: model)
        #expect(system.cachedRefreshRequests.last == [remaining.id])
        #expect(system.frameWriteCounts[held.id] == nil)
        #expect((system.unresponsiveApplicationRecoveryDeadlines[43] != nil) == !processExited)
        let sweeps = system.completeSweepCount
        await system.advance(by: .milliseconds(250))
        #expect(system.completeSweepCount == sweeps, "Retirement must not schedule repeated sweeps.")
    }
}
