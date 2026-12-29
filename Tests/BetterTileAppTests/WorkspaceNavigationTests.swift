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
        let receipt = DesktopStepReceipt(before: .init(down: 0, up: 0, modifiers: 0))
        var display: DisplayID { system.mainDisplay.id }
        var requests: [NativeSpaceID] = []
        var boundaries: [TimeInterval] = []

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

        /// Eight desktops. `middle` is the seventh and `away` the last.
        func useEightDesktops() {
            let order = [home] + (1...5).map { NativeSpaceID(rawValue: $0) } + [middle, away]
            system.desktopObservation?.knownSpacesByDisplay[display] = Set(order)
            system.desktopObservation?.desktopOrder[display] = order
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

        func run(afterActivation: Bool = false, activatesFirst: Bool = false, authorized: @escaping @MainActor () -> Bool = { true },
                 quiet: @escaping @MainActor (TimeInterval) -> Bool = { _ in true },
                 status: @escaping @MainActor (TimeInterval) -> DesktopStepReceipt.Status = { .confirmed(since: $0 + 1) },
                 beforeStep: @escaping @MainActor () -> Void = {},
                 step: (@MainActor (NativeSpaceID) -> DesktopStepResult)?) async -> BetterTileModel.WorkspaceArrival? {
            var travel = BetterTileModel.DesktopTravel(inputIsQuiet: quiet, status: { _, since in status(since) })
            if let step {
                travel.step = { [self] _, current, since, allowed in
                    beforeStep()
                    guard allowed() else { return .interrupted }
                    requests.append(current)
                    boundaries.append(since)
                    return step(current)
                }
            }
            travel.activatesFirst = { _ in activatesFirst }
            let origin = SavedLayoutDesktop(displayID: display, spaceID: home)
            return await system.drive { [self] in
                await model.navigateWorkspace(from: origin, to: away, started: 1, travel: travel,
                                              afterActivation: afterActivation, authorized: authorized)
            } ?? nil
        }
    }

    @Test func eachStepNeedsItsOwnSettledArrivalAndConfirmedPair() async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        var polls = 0
        let arrival = await trip.run(status: { since in
            polls += 1
            return polls <= 10 ? .pending : .confirmed(since: since + 1)
        }) { current in
            let next = current == trip.home ? trip.middle : trip.away
            #expect(!trip.model.isStabilizingSpace)
            #expect(trip.system.desktopObservation?.currentSpace(on: trip.display) == current)
            trip.arrive(next)
            return .posted(next, trip.receipt)
        }
        #expect(trip.requests == [trip.home, trip.middle])
        #expect(trip.boundaries == [1, 2])
        #expect(arrival?.desktop.spaceID == trip.away)
        #expect(arrival?.inputSince == 3)
        #expect(trip.system.applicationActivations.isEmpty)
    }

    @Test func numberedShortcutSkipsIntermediateStepsAndKeepsTheFirstInputBoundary() async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        var now: TimeInterval = 1
        let arrival = await trip.run(status: { _ in
            now += 1
            return .confirmed(since: now)
        }) { _ in
            trip.arrive(trip.away)
            return .posted(trip.away, trip.receipt)
        }
        #expect(trip.requests == [trip.home])
        #expect(arrival?.desktop.spaceID == trip.away)
        #expect(arrival?.inputSince == 2)
        #expect(trip.system.applicationActivations.isEmpty)
    }

    @Test(arguments: [false, true])
    func onlyAnUnavailableFirstStepCanActivateOnce(afterActivation: Bool) async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        trip.system.onApplicationActivation = { [unowned trip] _ in trip.arrive(trip.away) }
        let arrival = await trip.run(afterActivation: afterActivation) { _ in .unavailable }
        #expect(trip.requests == [trip.home])
        #expect(trip.system.applicationActivations.count == (afterActivation ? 0 : 1))
        #expect(arrival?.desktop.spaceID == (afterActivation ? nil : trip.away))
        #expect(trip.system.raiseRequests.isEmpty)
    }

    /// Without a numbered shortcut, an app that lives on the destination
    /// takes a long trip there in one move.
    @Test func anAppTakesALongTripInOneMove() async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        trip.system.onApplicationActivation = { [unowned trip] _ in trip.arrive(trip.away) }
        let arrival = await trip.run(activatesFirst: true) { _ in .unavailable }
        #expect(arrival?.desktop.spaceID == trip.away && trip.requests.isEmpty)
        #expect(trip.system.applicationActivations.count == 1 && trip.system.raiseRequests.isEmpty)
    }

    /// macOS took the request and stayed. The steps follow, once, unless the
    /// user did something else or the desktop moved after all.
    @Test(arguments: ["stays", "input", "revoked", "moves elsewhere"])
    func anActivationThatGoesNowhereDoesNotStrandTheUser(_ what: String) async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        var quiet = true, approved = true
        trip.system.onApplicationActivation = { [unowned trip] _ in
            switch what {
            case "input": quiet = false
            case "revoked": approved = false
            case "moves elsewhere": trip.arrive(trip.middle)
            default: break
            }
        }
        let arrival = await trip.run(activatesFirst: true, authorized: { approved }, quiet: { _ in quiet }) { current in
            let next = current == trip.home ? trip.middle : trip.away
            trip.arrive(next)
            return .posted(next, trip.receipt)
        }
        #expect(trip.system.applicationActivations.count == 1)
        #expect(trip.requests == (what == "stays" ? [trip.home, trip.middle] : []))
        #expect(arrival?.desktop.spaceID == (what == "stays" ? trip.away : nil))
    }

    /// macOS reports the desktop only when its slide ends, and a slow app comes
    /// to the front late. A step in that time would be a second move. No step
    /// follows either when the whole wait ends or a newer trip takes it over.
    @Test(arguments: ["slow slide", "slow app", "at the limit", "slow app stays", "newer trip"])
    func aLateActivationNeverMeetsAStep(_ what: String) async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        trip.system.onApplicationActivation = { [unowned trip] _ in
            let clock = trip.model.clock
            guard what != "at the limit" else { return }
            Task {
                if what == "newer trip" {
                    try? await clock.sleep(for: .milliseconds(300))
                    let newer = BetterTileModel.DesktopTravel(inputIsQuiet: { _ in true }, status: { _, _ in .pending }) { _, _, _, _ in
                        .posted(trip.middle, trip.receipt)
                    }
                    _ = await trip.model.navigateWorkspace(from: .init(displayID: trip.display, spaceID: trip.home), to: trip.middle,
                                                           started: 1, travel: newer)
                    return
                }
                if what.hasPrefix("slow app") {
                    try? await clock.sleep(for: .milliseconds(what == "slow app" ? 900 : 1_100))
                    trip.system.frontmostOverride = trip.system.windows[0].processIdentifier
                }
                guard what != "slow app stays" else { return }
                try? await clock.sleep(for: .milliseconds(700))
                trip.arrive(trip.away)
            }
        }
        let arrival = await trip.run(activatesFirst: true, beforeStep: { if what == "at the limit" { trip.arrive(trip.away) } }) { current in
            let next = current == trip.home ? trip.middle : trip.away
            trip.arrive(next)
            return .posted(next, trip.receipt)
        }
        #expect(trip.system.applicationActivations.count == 1 && trip.requests.isEmpty)
        #expect(arrival?.desktop.spaceID == (what == "slow slide" || what == "slow app" ? trip.away : nil))
    }

    /// The app in front has its only window on the destination, as after its
    /// last window here closed. Measured on macOS 27.0.1: the Accessibility
    /// request moves the desktop, `activate()` does not. An app that did not
    /// answer the first in time can still act on it, so each sent request gets
    /// its time. Only then do the steps start.
    @Test(arguments: [true, false], [true, false])
    func eachSentRequestGetsItsTimeBeforeAStep(inFront: Bool, accessibility: Bool) async throws {
        let trip = Trip()
        defer { trip.model.shutdown() }
        if inFront { trip.system.frontmostOverride = trip.system.windows[0].processIdentifier }
        trip.system.activationResult = accessibility ? .accessibility : .workspaceRequest
        let moves = accessibility || !inFront
        if moves { trip.system.onApplicationActivation = { [unowned trip] _ in trip.arrive(trip.away) } }
        let clock = trip.model.clock, began = clock.now
        var firstStep: Duration?
        let arrival = await trip.run(activatesFirst: true, beforeStep: { firstStep = firstStep ?? clock.now - began }) { current in
            let next = current == trip.home ? trip.middle : trip.away
            trip.arrive(next)
            return .posted(next, trip.receipt)
        }
        #expect(trip.system.applicationActivations.count == 1 && arrival?.desktop.spaceID == trip.away)
        #expect(trip.requests == (moves ? [] : [trip.home, trip.middle]))
        if !moves { #expect(try #require(firstStep) >= .milliseconds(1_200)) }
    }

    /// Desktop 7 has a number and Desktop 8 has none. Each move needs its own
    /// settled arrival. A stop that fails ends the trip where the user is.
    @Test(arguments: ["arrives", "after an activation", "no arrival", "input at the stop", "order", "wrong desktop", "too far"])
    func aTripByTheClosestNumberChecksItsStop(_ what: String) async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        trip.useEightDesktops()
        var atStop = false
        let arrival = await trip.run(activatesFirst: what == "after an activation", quiet: { _ in what != "input at the stop" || !atStop }) { current in
            #expect(!trip.model.isStabilizingSpace)
            if current == trip.middle { trip.arrive(trip.away); return .posted(trip.away, trip.receipt) }
            atStop = true
            switch what {
            case "no arrival": break
            case "wrong desktop": trip.arrive(.init(rawValue: 5))
            case "too far": return .posted(.init(rawValue: 99), trip.receipt)
            case "order":
                trip.system.desktopObservation?.desktopOrder[trip.display]?.swapAt(2, 3)
                trip.arrive(trip.middle)
            default: trip.arrive(trip.middle)
            }
            return .posted(trip.middle, trip.receipt)
        }
        let arrives = what == "arrives" || what == "after an activation"
        #expect(trip.requests == (arrives ? [trip.home, trip.middle] : [trip.home]))
        #expect(arrival?.desktop.spaceID == (arrives ? trip.away : nil))
        #expect(trip.system.applicationActivations.count == (what == "after an activation" ? 1 : 0))
    }

    /// Steps that cannot start after such an activation never send another.
    @Test func aFailedActivationIsNotRepeated() async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        let arrival = await trip.run(activatesFirst: true) { _ in .unavailable }
        #expect(arrival == nil && trip.requests == [trip.home] && trip.system.applicationActivations.count == 1)
    }

    /// The window that the user last used there belongs to an app that cannot
    /// bring the desktop, or an app did not say what it has. No other app
    /// comes to the front instead. An app with windows on two desktops can
    /// bring the wrong one, also when its focus is on the right one.
    @Test(arguments: ["front window of another app", "focus on the far window", "window on a third desktop",
                      "unread app"])
    func aLongTripActivatesOnlyAnAppThatIsSureToArrive(_ what: String) async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        switch what {
        case "unread app": trip.system.unreadVisibleApplicationBundles = ["com.example.Slow"]
        default:
            let far = trip.useOtherAppAway()
            if what != "front window of another app" { trip.system.applicationFocusedID = far }
            if what == "window on a third desktop" {
                trip.system.desktopObservation?.windowMembership[.init(rawValue: "other-home")] = [trip.middle]
                trip.system.onApplicationActivation = { [unowned trip] _ in trip.arrive(trip.middle) }
            }
        }
        let arrival = await trip.run(activatesFirst: true) { current in
            let next = current == trip.home ? trip.middle : trip.away
            trip.arrive(next)
            return .posted(next, trip.receipt)
        }
        #expect(trip.system.applicationActivations.isEmpty && trip.requests == [trip.home, trip.middle])
        #expect(arrival?.desktop.spaceID == trip.away)
    }

    @Test(arguments: ["before", "fallback", "after step"])
    func aRevokedRestoreCannotPostAnotherStepOrActivate(_ stop: String) async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        var approved = stop != "before"
        trip.system.onApplicationActivation = { [unowned trip] _ in trip.arrive(trip.away) }
        let arrival = await trip.run(authorized: { approved }) { current in
            approved = false
            guard stop == "after step" else { return .unavailable }
            let next = current == trip.home ? trip.middle : trip.away
            trip.arrive(next)
            return .posted(next, trip.receipt)
        }
        #expect(arrival == nil)
        #expect(trip.requests == (stop == "before" ? [] : [trip.home]))
        #expect(trip.system.applicationActivations.isEmpty)
        #expect(trip.system.raiseRequests.isEmpty)
    }

    enum Stop: CaseIterable {
        case noPair, noise, input, wrongDesktop, reordered, noArrival, unavailableAfterStep, cancelled
    }

    @Test(arguments: Stop.allCases)
    func aPostedStepNeverFallsBackOrRetries(_ stop: Stop) async {
        let trip = Trip()
        defer { trip.model.shutdown() }
        let arrival = await trip.run(quiet: { since in stop != .input || since == 1 }, status: { _ in
            switch stop {
            case .noPair: .pending
            case .noise: .interrupted
            default: .confirmed(since: 2)
            }
        }) { current in
            if current == trip.middle { return .unavailable }
            if stop == .cancelled { withUnsafeCurrentTask { $0?.cancel() } }
            if stop == .reordered {
                trip.system.desktopObservation?.desktopOrder[trip.display] = [trip.home, trip.away, trip.middle]
            }
            if stop != .noArrival { trip.arrive(stop == .wrongDesktop ? trip.away : trip.middle) }
            return .posted(trip.middle, trip.receipt)
        }
        #expect(arrival == nil)
        #expect(trip.requests == (stop == .unavailableAfterStep ? [trip.home, trip.middle] : [trip.home]))
        #expect(trip.system.applicationActivations.isEmpty && trip.system.raiseRequests.isEmpty)
    }

    // MARK: Without desktop shortcuts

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
        let arrival = await trip.run(authorized: { approved }, quiet: { _ in quiet }, step: nil)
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
                                                           started: 1, travel: .init(inputIsQuiet: { _ in true }))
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
        let arrival = await trip.run(step: nil)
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
        let arrival = await trip.run(step: nil)
        #expect(trip.system.applicationActivations == [trip.system.windows[0].processIdentifier])
        #expect(arrival?.desktop.spaceID == trip.away && trip.system.raiseRequests.isEmpty)
    }
}
