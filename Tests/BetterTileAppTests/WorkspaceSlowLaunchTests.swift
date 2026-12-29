// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Foundation
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// Mail needs longer to start than one desktop waits for it.
@MainActor @Suite(.appTestApplication) struct WorkspaceSlowLaunchTests {
    private static let mail = "com.example.Mail"

    /// Desktops 1, 2 and 3 each miss a Mail window. Restore begins on 2 and ends on 1, where the user is.
    /// - Parameter launched: Whether Restore has to start Mail. Otherwise it started at login.
    private func world(launched: Bool) async throws -> DesktopWorld {
        let world = try DesktopWorld(mode: .manual)
        var closed = [WindowID]()
        for (space, app) in [(UInt64(1), "Music"), (2, "Notes"), (3, "Maps")] {
            closed.append(world.add("Mail", on: space))
            world.add(app, on: space)
        }
        await world.tour()
        try #require(await world.save() == nil)
        for id in closed { world.remove(id) }
        await world.settle()
        if launched { world.launcher.quit = [Self.mail] } else { world.launcher.starting = [Self.mail] }
        world.launcher.opens = { [unowned world] _ in
            if launched, world.launcher.launches.count == 1, world.newWindows.isEmpty { world.launcher.starting = [Self.mail] }
            else { show(in: world) }
        }
        return world
    }

    /// The process that macOS started shows a window on the current desktop.
    private func show(in world: DesktopWorld) {
        world.send(.created, world.add("Mail", on: world.current, process: 900))
    }

    /// The start of Mail ends when Restore gets to this desktop.
    private func arriving(on space: UInt64, in world: DesktopWorld, _ body: @escaping () -> Void) {
        world.onVisit = { [unowned world] in
            guard $0 == space else { return }
            world.onVisit = nil
            world.launcher.starting = []
            body()
        }
    }

    private func mailWindows(in world: DesktopWorld) -> [UInt64] {
        world.system.windows.filter { $0.bundleIdentifier == Self.mail }.compactMap { world.place($0.id) }.sorted()
    }

    private func count(_ text: String, in message: String) -> Int { message.components(separatedBy: text).count - 1 }

    @Test(arguments: [false, true], [UInt64(3), 1])
    func everyDesktopGetsItsWindowOnceTheAppIsReady(launched: Bool, on space: UInt64) async throws {
        let world = try await world(launched: launched)
        defer { world.onVisit = nil; world.close() }
        arriving(on: space, in: world) {}
        #expect(await world.restore() == nil)
        let message = world.model.statusMessage ?? "-"
        #expect(mailWindows(in: world) == [1, 2, 3], "\(message)")
        #expect(!message.contains("Mail"), "\(message)")
        // One start, one reopen and a New Window for each other place.
        #expect(world.launcher.launches.count == (launched ? 2 : 1) && world.newWindows.count == 2)
        #expect(world.current == 1)
    }

    /// The app finishes while Restore checks desktop 3. Stop the command on its way back to 1.
    @Test(arguments: ["opens", "shows its own window", "quits", "replaced"])
    func cancellationCountsALateLaunchOnce(_ outcome: String) async throws {
        let world = try await world(launched: true)
        defer { world.onVisit = nil; world.close() }
        let saved = world.saved
        arriving(on: 3, in: world) { [unowned world] in
            switch outcome {
            case "shows its own window": world.send(.created, world.add("Mail", on: 3, process: 900))
            case "quits": world.launcher.quit.insert(Self.mail)
            case "replaced": world.launcher.launchDate.addTimeInterval(1)
            default: break
            }
            world.onVisit = { [unowned world] space in
                if space == 1 { world.runtime.cancelSetup() }
            }
        }
        let message = try #require(await world.restore())
        #expect(message.hasPrefix("Restore cancelled."), "\(message)")
        let started = outcome == "opens" || outcome == "shows its own window"
        #expect(mailWindows(in: world) == (started ? [3] : []))
        #expect(message.contains("1 app opened.") == started, "\(message)")
        #expect(world.saved == saved)
    }

    /// A panel that changes shows progress. It gets a longer wait, but no second one either.
    @Test(arguments: [false, true], [false, true])
    func aStartThatNeverEndsCostsOneWait(launched: Bool, hasPanels: Bool) async throws {
        let world = try await world(launched: launched)
        defer { world.onPause = nil; world.close() }
        let start = world.model.clock.now
        var panel: WindowID?, changed = start
        if hasPanels {
            world.onPause = { [unowned world] in
                guard world.launcher.starting == [Self.mail], world.model.clock.now - changed >= .seconds(4) else { return }
                changed = world.model.clock.now
                if let last = panel { world.remove(last); panel = nil } else {
                    let new = world.add("Mail", on: world.current, process: 900)
                    world.edit(new) { $0.isFloating = true }
                    panel = new
                }
            }
        }
        #expect(await world.restore() == nil)
        let message = world.model.statusMessage ?? "-"
        #expect(world.model.clock.now - start < .seconds(hasPanels ? 30 : 14), "\(world.model.clock.now - start)")
        #expect(count("Mail", in: message) == 1 && message.contains("Mail was still starting."), "\(message)")
        #expect(world.launcher.launches.count == (launched ? 1 : 0) && world.newWindows.isEmpty)
        #expect(world.visits == [2, 3, 1])
    }

    /// Mail brings back its three windows by itself. A request would leave one too many.
    @Test(arguments: [false, true])
    func windowsThatComeByThemselvesNeedNoRequest(launched: Bool) async throws {
        let world = try await world(launched: launched)
        defer { (world.onPause, world.onVisit) = (nil, nil); world.close() }
        arriving(on: 3, in: world) { [unowned world] in
            let start = world.model.clock.now
            var shown = 0
            world.onPause = { [unowned world] in
                guard shown < 3, world.model.clock.now - start >= .seconds(shown + 1) else { return }
                shown += 1
                show(in: world)
            }
        }
        #expect(await world.restore() == nil)
        let message = world.model.statusMessage ?? "-"
        #expect(mailWindows(in: world) == [1, 2, 3] && !message.contains("Mail"), "\(message)")
        #expect(world.launcher.launches.count == (launched ? 1 : 0) && world.newWindows.isEmpty)
    }

    /// Restore started one process. Nothing else gets its next request, and Mail does not start twice.
    @Test(arguments: ["quits", "is replaced", "is replaced and shows a window", "is turned off"])
    func aLaterDesktopKeepsTheLimitsOfTheLaunch(_ change: String) async throws {
        let world = try await world(launched: true)
        defer { world.onVisit = nil; world.close() }
        arriving(on: 3, in: world) { [unowned world] in
            switch change {
            case "quits": world.launcher.quit = [Self.mail]
            case "is turned off": world.model.configuration.applicationRules.set(.ignoreEverywhere, for: Self.mail)
            default:
                // macOS can give the same number to the next process.
                world.launcher.launchDate.addTimeInterval(5)
                if change == "is replaced and shows a window" { show(in: world) }
            }
        }
        #expect(await world.restore() == nil)
        let message = world.model.statusMessage ?? "-"
        #expect(world.launcher.launches == [Self.mail] && world.newWindows.isEmpty)
        #expect(count("Mail", in: message) == 1 && !message.contains("still starting"), "\(message)")
        #expect(message.contains("Per-App Rules") == (change == "is turned off"), "\(message)")
    }

    /// The user works on Desktop 2 when it is done. Restore goes back there, but only Mail still comes.
    @Test(arguments: [false, true])
    func theLateWindowLeavesTheWorkOfTheUserAlone(launched: Bool) async throws {
        let world = try await world(launched: launched)
        defer { (world.onLook, world.onVisit) = (nil, nil); world.close() }
        let notes = try #require(world.system.windows.first { $0.bundleIdentifier == "com.example.Notes" }?.id)
        world.onLook = { [unowned world] in
            guard world.runtime.setup.progress == "Restoring Desktop 3…" else { return }
            (world.onLook, world.clicks) = (nil, 1)
            world.minimize(notes)
        }
        arriving(on: 3, in: world) {}
        #expect(await world.restore() == nil)
        #expect(world.onLook == nil && world.place(notes) == nil)
        #expect(mailWindows(in: world) == [1, 2, 3], "\(world.model.statusMessage ?? "-")")
    }

    /// macOS never confirms the launch, so Mail can still open. Nothing asks for it again.
    private struct SilentLauncher: PaneApplicationLaunching {
        let base: WorldLauncher
        func setupOpening(for application: ApplicationChoice) -> SetupAppOpening? { base.setupOpening(for: application) }
        func runningApplicationBundleIdentifiers() -> Set<String> { [] }
        func runningInstances(of application: ApplicationChoice) -> [PaneApplicationInstance] { base.runningInstances(of: application) }
        func isAlive(_ instance: PaneApplicationInstance, of application: ApplicationChoice) -> Bool { base.isAlive(instance, of: application) }
        func launch(_ application: ApplicationChoice) async throws -> PaneApplicationInstance {
            base.launches.append(application.id)
            throw ApplicationReopenCompletion.NoReply()
        }
    }

    @Test func anUnconfirmedLaunchHasOneReasonAndNoSecondRequest() async throws {
        let world = try await world(launched: true)
        defer { world.close() }
        let runtime = world.runtime
        try #require(runtime.beginSetup(.restore, revision: runtime.setup.revision, actions: { world.actions },
                                        launcher: SilentLauncher(base: world.launcher)) == nil)
        try #require(await world.system.waitFor(timeout: .seconds(600)) { !runtime.setup.busy })
        let message = runtime.setup.problem ?? world.model.statusMessage ?? "-"
        #expect(world.launcher.launches == [Self.mail] && world.newWindows.isEmpty)
        #expect(count("Mail", in: message) == 1 && message.contains("Mail may still open."), "\(message)")
    }

    /// Apply starts Mail and goes on with Notes. Then Mail quits, and an unexpected window or
    /// another desktop ends that step. Mail had its start.
    @Test(arguments: ["Pages comes", "the user leaves"])
    func aLaunchedAppThatQuitsDoesNotStartAgain(_ event: String) async throws {
        let world = try DesktopWorld(mode: .manual)
        defer { world.close() }
        world.model.configuration.resultPills = .never
        world.add("Music", on: 2)
        await world.tour()
        let notes = "com.example.Notes", pages = "com.example.Pages"
        world.launcher.quit = [Self.mail, notes]
        // A window can come from an app that BetterTile cannot open.
        let applier = try #require(world.model.savedLayoutApplier), find = applier.application
        applier.application = { $0 == pages ? nil : find($0) }
        world.launcher.opens = { [unowned world] app in
            guard app == notes else { world.launcher.starting = [Self.mail]; return }
            world.open("Notes")
            world.launcher.starting = []
            world.launcher.quit.insert(Self.mail)
            guard event == "the user leaves" else { world.open("Pages"); return }
            world.refusedVisits = [world.visitTries + 1, world.visitTries + 2]
            Task { @MainActor in await world.go(to: 2) }
        }
        let run = try await world.apply(DesktopWorld.columns("Mail|Pages", "Mail", "Notes"))
        #expect(world.launcher.launches == [Self.mail, notes] && world.newWindows.isEmpty)
        #expect(run.result.placed == (event == "Pages comes" ? 2 : 1), "\(run.presentation.pillDetail)")
        #expect(run.presentation.pillDetail.contains("couldn’t open a window of Mail"), "\(run.presentation.pillDetail)")
    }
}
