// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import BetterTileTestSupport
import Testing
@testable import BetterTileApp
@testable import BetterTileMacOS

/// The layout takes Mail from desktop 5 of the second display, where Adaptive gave it no pane. Adaptive forgets a window
/// that leaves. After Undo, Mail must be there as before and not as a new window.
@MainActor @Suite(.appTestApplication) struct SavedLayoutAdaptiveSourceTests {
    enum Kind: CaseIterable { case alone, floating, withoutRoom }
    private struct Known: Equatable {
        var root: BentoNode?, floating: Set<WindowID>, automatic: Set<WindowID>, isPlaced: Bool
    }
    @MainActor private struct Scene {
        let world: DesktopWorld, applier: SavedLayoutApplier, mail: WindowID, notes: WindowID
        let before: [WindowID: BTRect], known: Known?
        func undo() async { _ = await world.system.drive { await applier.undoLastApply() } }
        /// Each window that opens or closes makes BetterTile check both displays.
        func check() async {
            for _ in 0..<3 {
                let timer = world.add("Timer", on: world.current)
                world.send(.created, timer)
                await world.settle(1)
                world.remove(timer)
                await world.settle(1)
            }
        }
        /// Mail does not answer in time.
        func undoWithoutMail() async {
            world.system.ignoredFrameWriteWindowIDs = [mail]
            await undo()
            world.system.ignoredFrameWriteWindowIDs = []
        }
        /// Mail answers every write after this time, and then says that it moved.
        func answerLate(after delay: Duration, didMove: (@MainActor (DesktopWorld) -> Void)? = nil) {
            world.system.ignoredFrameWriteWindowIDs = [mail]
            world.system.onFrameWrite = { [mail, unowned world] id, frame in
                guard id == mail else { return }
                let count = world.system.frameWriteCounts[id]
                Task {
                    guard let clock = world.system.manualClock else { return }
                    // When checking the exact return, let the cancellation finish
                    // between ticks instead of jumping straight to a late answer.
                    let end = clock.now.advanced(by: delay)
                    do {
                        if didMove != nil {
                            while end - clock.now > .milliseconds(10) { try await clock.sleep(for: .milliseconds(10)) }
                        }
                        if clock.now < end { try await clock.sleep(until: end) }
                    }
                    catch { return }
                    guard world.system.frameWriteCounts[id] == count else { return }
                    let display = world.system.availableDisplays.first { $0.frame.contains(frame.center) }!.id
                    world.edit(id) { $0.frame = frame; $0.displayID = display }
                    let space = world.shown(on: display)
                    world.system.desktopObservation?.windowMembership[id] = [.init(rawValue: space)]
                    world.send(.moved, id)
                    didMove?(world)
                }
            }
        }
        /// Mail comes to the desktop that the second display shows.
        func bringMail(below: Double = 0, size: BTSize? = nil) {
            let display = world.display(of: 5).id, space = world.system.desktopObservation!.currentSpace(on: display)!
            world.edit(mail) { $0.frame = before[mail]!; $0.frame.origin.y += below; $0.displayID = display; if let size { $0.frame.size = size } }
            world.system.desktopObservation?.windowMembership[mail] = [space]
            world.send(.moved, mail)
        }
    }
    private func known(_ world: DesktopWorld) -> Known? {
        world.session(5).map {
            .init(root: $0.bentoState.root, floating: $0.bentoState.floatingWindowIDs,
                  automatic: $0.automaticallyFloatingWindowIDs, isPlaced: $0.hasAppliedSingleWindowPlacement)
        }
    }

    /// Mail is on desktop 5 and Notes on desktop 1.
    private func scene(_ kind: Kind, target: LayoutMode = .manual, isApplied: Bool = true) async throws -> Scene {
        let world = try DesktopWorld(mode: .manual, twoDisplays: true), other = world.display(of: 5)
        world.model.configuration.resultPills = .never
        world.runtime.applyActions = { [unowned world] in world.actions }
        world.runtime.applyLauncher = { [unowned world] in world.launcher }
        let applier = try #require(world.model.savedLayoutApplier)
        world.identifyAllWindows(for: applier)
        let notes = world.add("Notes", on: 1), minimum = kind == .withoutRoom ? BTSize(width: 480, height: 450) : nil
        if kind != .alone { for app in ["Pages", "Slides"] { world.add(app, on: 5, minimum: minimum) } }
        func openMail() -> WindowID { world.add("Mail", on: 5, minimum: minimum) }
        var mail: WindowID?
        if kind != .withoutRoom { mail = openMail() }
        await world.tour()
        switch kind {
        case .alone:
            world.model.setActiveMode(.bento, on: other.id)
            await world.settle()
            world.edit(mail!) { $0.frame = .init(x: other.frame.minX + 108, y: 76, width: 558, height: 431) }
            world.send(.resized, mail!)
        case .floating:
            var layout = DesktopWorld.columns("Pages", "Slides")
            layout.slots.append(.init(id: "float", prefer: [.app("com.example.Mail")]))
            layout.floats = [.init(slot: "float", rect: .init(x: 0.1, y: 0.25, width: 0.3, height: 0.5))]
            let last = applier.lastRun?.date
            applier.start(layout, displayID: other.id)
            try #require(await world.system.waitFor { !applier.isBusy && applier.lastRun?.date != last })
        case .withoutRoom:
            world.model.setActiveMode(.bento, on: other.id)
            await world.settle()
            mail = openMail()
            world.send(.created, mail!)
        }
        if target == .bento { world.model.setActiveMode(.bento, on: world.screen.id) }
        await world.settle()
        let taken = try #require(mail)
        let sourceState = try #require(known(world))
        try #require(sourceState.isPlaced == (kind == .alone) && sourceState.floating == (kind == .alone ? [] : [taken])
            && sourceState.automatic == (kind == .withoutRoom ? [taken] : []), "\(sourceState)")
        let scene = Scene(world: world, applier: applier, mail: taken, notes: notes, before: world.frames, known: sourceState)
        guard isApplied else { return scene }
        let run = try await world.apply(target == .bento ? DesktopWorld.columns("Mail", "Notes") : DesktopWorld.halves("Mail", "Notes"))
        try #require(run.result.placed == 2 && world.place(taken) == 1 && applier.canUndo, "\(run.presentation.message)")
        await world.settle()
        return scene
    }

    /// - Parameter source: The desktop that the second display shows when the user chooses Undo.
    /// - Parameter target: The same for the first display.
    @Test(arguments: Kind.allCases, [(5, 1), (6, 1), (5, 3)] as [(UInt64, UInt64)])
    func theWindowIsThereAsBefore(_ kind: Kind, from desktops: (source: UInt64, target: UInt64)) async throws {
        let scene = try await scene(kind), world = scene.world
        defer { world.close() }
        await scene.check()
        if desktops.source != 5 { await world.go(to: desktops.source); await world.settle() }
        if desktops.target != 1 { await world.go(to: desktops.target); await world.settle() }
        await scene.undo()
        await scene.check()
        #expect(world.frames == scene.before && known(world) == scene.known, "\(String(describing: known(world)))")
        #expect(!scene.applier.canUndo && scene.applier.message == "Previous window frames restored.")
    }

    /// Notes ignores the first Undo. Adaptive must not move Mail before the second one.
    @Test(arguments: Kind.allCases) func anotherUndoFindsTheWindowInItsPlace(_ kind: Kind) async throws {
        let scene = try await scene(kind), world = scene.world
        defer { world.close() }
        await scene.check()
        world.system.ignoredFrameWriteWindowIDs = [scene.notes]
        await scene.undo()
        world.system.ignoredFrameWriteWindowIDs = []
        await scene.check()
        #expect(world.place(scene.mail) == 5 && scene.applier.canUndo, "\(scene.applier.message ?? "")")
        await scene.undo()
        await scene.check()
        #expect(world.frames == scene.before && known(world) == scene.known, "\(scene.applier.message ?? "")")
        #expect(!scene.applier.canUndo)
    }

    /// BetterTile can check the displays while Undo waits for its last checkpoint. Escape there can also stop Undo after
    /// the user moved another window. Then every window stays where it is.
    @Test(arguments: [Kind.alone, .floating], [false, true]) func aCheckDuringUndoWaits(_ kind: Kind, isStopped: Bool) async throws {
        let scene = try await scene(kind), world = scene.world
        defer { world.close() }
        await scene.check()
        world.model.savedLayoutInputCheckpoint = {
            world.model.watchdog()
            if isStopped { world.edit(scene.notes) { $0.frame.origin.y += 40 } }
            return !isStopped
        }
        await scene.undo()
        await scene.check()
        #expect(world.frame(scene.mail) == scene.before[scene.mail] && known(world) == scene.known, "\(scene.applier.message ?? "")")
        #expect(scene.applier.canUndo == isStopped)
    }

    /// Mail goes back long after Undo has reported that it did not. BetterTile has checked the display by then.
    @Test(arguments: [Kind.alone, .floating], [LayoutMode.manual, .bento])
    func theWindowCanComeBackLate(_ kind: Kind, target: LayoutMode) async throws {
        let scene = try await scene(kind, target: target), world = scene.world
        defer { world.close() }
        world.model.watchdog()
        scene.answerLate(after: .milliseconds(900))
        await scene.undo()
        try #require(world.place(scene.mail) == 1 && scene.applier.message == "Mail didn’t go back to its place.")
        world.model.watchdog()
        await world.settle()
        world.model.watchdog()
        #expect(world.frames == scene.before && known(world) == scene.known && scene.applier.canUndo, "\(String(describing: known(world)))")
        await scene.undo()
        await world.settle()
        world.model.watchdog()
        #expect(world.frames == scene.before && known(world) == scene.known && !scene.applier.canUndo, "\(scene.applier.message ?? "")")
    }

    /// BetterTile can check the display between the two parts of a late answer.
    @Test func aLateWindowCanTakeItsSizeAfterItsPlace() async throws {
        let scene = try await scene(.alone), world = scene.world, size = try #require(world.frame(scene.mail)?.size)
        defer { world.close() }
        await scene.undoWithoutMail()
        await scene.check()
        scene.bringMail(size: size)
        await scene.check()
        #expect(world.frame(scene.mail)?.size == size, "BetterTile did not wait for the size.")
        world.edit(scene.mail) { $0.frame = scene.before[scene.mail]! }
        world.send(.resized, scene.mail)
        await scene.check()
        #expect(world.frames == scene.before && known(world) == scene.known && scene.applier.canUndo)
    }

    enum Other: CaseIterable { case byHand, otherProcess, replaced, otherDesktop, modeChanged, minimizedLater, movedLater }
    /// Only the late answer of Mail counts. Adaptive places every other window that is alone as usual.
    @Test(arguments: Other.allCases) func anotherArrivalIsPlacedAsUsual(_ other: Other) async throws {
        let scene = try await scene(.alone), world = scene.world, display = world.display(of: 5)
        defer { world.close() }
        if other == .otherDesktop {
            await world.go(to: 6)
            world.model.setActiveMode(.bento, on: display.id)
            await world.go(to: 5)
            await world.settle()
        }
        await scene.undoWithoutMail()
        await scene.check()
        try #require(world.place(scene.mail) == 1 && scene.applier.canUndo && known(world)?.isPlaced == false)
        switch other {
        case .byHand: scene.bringMail(below: 40)
        case .otherProcess:
            world.edit(scene.mail) { $0.processIdentifier += 1 }
            scene.bringMail()
        case .replaced:
            world.system.pickerBindingRevision += 1
            world.system.pickerReboundAt[scene.mail] = world.system.pickerBindingRevision
            scene.bringMail()
        case .otherDesktop:
            await world.go(to: 6)
            await world.settle()
            scene.bringMail()
        case .modeChanged:
            for mode in [LayoutMode.manual, .bento] { world.model.setActiveMode(mode, on: display.id); await world.settle() }
            scene.bringMail()
        case .minimizedLater, .movedLater:
            scene.bringMail()
            await scene.check()
            try #require(world.frame(scene.mail) == scene.before[scene.mail])
            if other == .minimizedLater {
                world.minimize(scene.mail)
                await world.settle()
                try world.system.setMinimized(false, for: scene.mail)
                break
            }
            if other == .movedLater {
                world.edit(scene.mail) { $0.frame = .init(x: 100, y: 100, width: 520, height: 460); $0.displayID = world.screen.id }
                world.system.desktopObservation?.windowMembership[scene.mail] = [.init(rawValue: 1)]
                world.send(.moved, scene.mail)
            }
            await scene.check()
            scene.bringMail()
        }
        await scene.check()
        #expect(world.frame(scene.mail)?.size.width == display.visibleFrame.size.width, "\(String(describing: world.frame(scene.mail)))")
    }

    /// Escape stops Apply after BetterTile has checked the displays. Mail goes back before or after Apply ends, and
    /// BetterTile checks again right after that.
    @Test(arguments: [Kind.alone, .withoutRoom], [60, 450]) func aStoppedApplyLeavesTheWindowAsBefore(_ kind: Kind, delay: Int) async throws {
        let scene = try await scene(kind, isApplied: false), world = scene.world
        defer { world.close() }
        var checkedDuringApply: Bool?
        world.model.savedLayoutInputCheckpoint = {
            world.model.watchdog()
            scene.answerLate(after: .milliseconds(delay)) { [weak applier = scene.applier, mail = scene.mail] world in
                guard world.place(mail) == 5 else { return }
                checkedDuringApply = applier?.isRunning
                world.model.watchdog()
            }
            scene.applier.cancel()
            return false
        }
        _ = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        await world.settle()
        await scene.check()
        #expect(checkedDuringApply == (delay == 60))
        #expect(world.frames == scene.before && known(world) == scene.known, "\(String(describing: known(world)))")
    }

    /// A desktop change also makes BetterTile check the display, and that check does not wait.
    @Test func aStoppedApplyAfterADesktopChangeLeavesTheWindowAsBefore() async throws {
        let scene = try await scene(.alone, isApplied: false), world = scene.world
        defer { world.close() }
        world.model.savedLayoutInputCheckpoint = {
            await world.go(to: 6)
            await world.go(to: 5)
            #expect(known(world)?.isPlaced == false)
            scene.applier.cancel()
            return false
        }
        _ = try await world.apply(DesktopWorld.halves("Mail", "Notes"))
        await scene.check()
        #expect(world.frames == scene.before && known(world) == scene.known, "\(String(describing: known(world)))")
    }

    /// Undo tells Adaptive about Mail and nothing else. What changed on that desktop since stays.
    @Test func laterChangesOnTheOtherDisplayStay() async throws {
        let scene = try await scene(.alone), world = scene.world
        defer { world.close() }
        await scene.check()
        let pages = world.add("Pages", on: 5)
        world.send(.created, pages)
        await world.settle()
        try #require(world.frame(pages)?.size.width == 1000 && scene.applier.canUndo)
        await scene.undo()
        await scene.check()
        // Two windows share an Adaptive desktop.
        #expect(Set(world.session(5)?.bentoState.root?.windowIDs ?? []) == [scene.mail, pages])
        #expect(world.session(5)?.hasAppliedSingleWindowPlacement == false)
    }
}
