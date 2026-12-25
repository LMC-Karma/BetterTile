// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

@MainActor @Suite(.appTestApplication) struct WorkspaceNavigationTests {
    @MainActor private final class Trip {
        let system = makeManualWindowSystem(drivingPolicyDeadlines: true)
        let model: BetterTileModel
        let home = NativeSpaceID(rawValue: 10)
        let middle = NativeSpaceID(rawValue: 11)
        let away = NativeSpaceID(rawValue: 12)
        var display: DisplayID { system.mainDisplay.id }

        init() {
            let display = system.mainDisplay.id
            system.desktopObservation = .init(currentSpaceByDisplay: [display: home],
                knownSpacesByDisplay: [display: [home, middle, away]],
                windowMembership: [system.windows[0].id: [away]])
            system.desktopObservation?.desktopOrder[display] = [home, middle, away]
            model = makeModel(system: system)
            model.configuration.defaultLayoutMode = .manual
            // Another app is in front of the empty desktop where the trip starts.
            system.frontmostOverride = 777
        }

        func arrive(_ space: NativeSpaceID) {
            system.desktopObservation?.currentSpaceByDisplay[display] = space
            model.beginActiveSpaceStabilization()
        }

        /// The app "other" has a window on both ends. The user last used the
        /// one that is away.
        func useOtherAppAway() -> WindowID {
            var there = system.windows[0]
            there.id = .init(rawValue: "other-away")
            there.processIdentifier = 4321
            there.bundleIdentifier = "com.example.Other"
            var here = there
            here.id = .init(rawValue: "other-home")
            system.windows += [there, here]
            system.desktopObservation?.windowMembership[there.id] = [away]
            system.desktopObservation?.windowMembership[here.id] = [home]
            system.desktopObservation?.currentSpaceByDisplay[display] = away
            system.focusedID = there.id
            system.frontmostOverride = nil
            _ = model.observeWorkspace()
            system.frontmostOverride = 777
            system.desktopObservation?.currentSpaceByDisplay[display] = home
            system.focusedID = here.id
            return there.id
        }

        func run(afterActivation: Bool = false, authorized: @escaping @MainActor () -> Bool = { true },
                 quiet: @escaping @MainActor (TimeInterval) -> Bool = { _ in true }) async -> BetterTileModel.WorkspaceArrival? {
            let origin = SavedLayoutDesktop(displayID: display, spaceID: home)
            return await system.drive { [self] in
                await model.navigateWorkspace(from: origin, to: away, started: 1, afterActivation: afterActivation,
                                              inputIsQuiet: quiet, authorized: authorized)
            } ?? nil
        }
    }

    /// An app that lives on the destination brings it in one move. After an
    /// activation that was already sent, there is no second one.
    @Test(arguments: [false, true])
    func anAppBringsItsDesktopOnce(afterActivation: Bool) async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        trip.system.onApplicationActivation = { [unowned trip] _ in trip.arrive(trip.away) }
        let arrival = await trip.run(afterActivation: afterActivation)
        #expect(trip.system.applicationActivations.count == (afterActivation ? 0 : 1))
        #expect(arrival?.desktop.spaceID == (afterActivation ? nil : trip.away))
        #expect(afterActivation || arrival?.inputSince == 1)
        #expect(trip.system.raiseRequests.isEmpty)
    }

    /// macOS took the request, and the visit did not reach its desktop.
    @Test(arguments: ["stays", "input", "revoked", "moves elsewhere", "order changes"])
    func anActivationThatGoesNowhereIsNotRepeated(_ what: String) async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        var quiet = true, approved = true
        trip.system.onApplicationActivation = { [unowned trip] _ in
            switch what {
            case "input": quiet = false; trip.arrive(trip.away)
            case "revoked": approved = false; trip.arrive(trip.away)
            case "moves elsewhere": trip.arrive(trip.middle)
            case "order changes":
                trip.system.desktopObservation?.desktopOrder[trip.display] = [trip.home, trip.away, trip.middle]
                trip.arrive(trip.away)
            default: break
            }
        }
        let arrival = await trip.run(authorized: { approved }, quiet: { _ in quiet })
        #expect(arrival == nil)
        #expect(trip.system.applicationActivations.count == 1 && trip.system.raiseRequests.isEmpty)
    }

    /// macOS reports the desktop only when its slide ends, and a slow app comes
    /// to the front late.
    @Test(arguments: ["slow slide", "slow app", "newer trip"])
    func aLateDesktopStillArrives(_ what: String) async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        trip.system.onApplicationActivation = { [unowned trip] _ in
            let clock = trip.model.clock
            guard trip.system.applicationActivations.count == 1 else { return }
            Task {
                if what == "newer trip" {
                    try? await clock.sleep(for: .milliseconds(300))
                    _ = await trip.model.navigateWorkspace(from: .init(displayID: trip.display, spaceID: trip.home), to: trip.away,
                                                           started: 1, inputIsQuiet: { _ in true })
                    return
                }
                if what == "slow app" {
                    try? await clock.sleep(for: .milliseconds(900))
                    trip.system.frontmostOverride = trip.system.windows[0].processIdentifier
                }
                try? await clock.sleep(for: .milliseconds(700))
                trip.arrive(trip.away)
            }
        }
        let arrival = await trip.run()
        // A newer trip takes over the wait of the old one.
        #expect(arrival?.desktop.spaceID == (what == "newer trip" ? nil : trip.away))
        #expect(trip.system.applicationActivations.count == (what == "newer trip" ? 2 : 1))
    }

    /// The window that the user last used there belongs to an app that cannot
    /// bring the desktop, or an app did not say what it has. No other app
    /// comes to the front instead. An app with windows on two desktops can
    /// bring the wrong one, also when its focus is on the right one.
    @Test(arguments: ["front window of another app", "focus on the far window", "window on a third desktop",
                      "unread app"])
    func aVisitActivatesOnlyAnAppThatIsSureToArrive(_ what: String) async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        switch what {
        case "unread app": trip.system.unreadVisibleApplicationBundles = ["com.example.Slow"]
        default:
            let far = trip.useOtherAppAway()
            if what != "front window of another app" { trip.system.applicationFocusedID = far }
            if what == "window on a third desktop" {
                trip.system.desktopObservation?.windowMembership[.init(rawValue: "other-home")] = [trip.middle]
            }
        }
        trip.system.onApplicationActivation = { [unowned trip] _ in trip.arrive(trip.away) }
        let arrival = await trip.run()
        #expect(trip.system.applicationActivations == [trip.system.windows[0].processIdentifier])
        #expect(arrival?.desktop.spaceID == trip.away && trip.system.raiseRequests.isEmpty)
    }

    @Test func aRevokedRestoreCannotActivate() async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        let arrival = await trip.run(authorized: { false })
        #expect(arrival == nil && trip.system.applicationActivations.isEmpty && trip.system.raiseRequests.isEmpty)
    }
}
