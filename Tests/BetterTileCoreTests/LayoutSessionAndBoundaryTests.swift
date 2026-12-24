import Foundation
import Testing
@testable import BetterTileCore

private let sessionDisplay = DisplayID(rawValue: "main")

@Test func restoringAnEmptySpaceKeepsTheActiveSessionAndItsWindows() throws {
    var store = LayoutSessionStore()
    let first = NativeSpaceID(rawValue: 1)
    let second = NativeSpaceID(rawValue: 2)
    let other = SavedLayoutDesktop(displayID: sessionDisplay, spaceID: second)
    let active = SavedLayoutDesktop(displayID: sessionDisplay, spaceID: first)
    let window = WindowID(rawValue: "visible")
    let original = store.activate(displayID: sessionDisplay, windowIDs: [window], focusedWindowID: window,
                                  defaultMode: .manual, reuseActiveWhenUnmatched: false, nativeSpaceID: first).session
    let changedOccupied = store.restoreEmptyMode(.bento, on: active, current: first)
    let changedStale = store.restoreEmptyMode(.bento, on: other, current: second)
    let changedInactive = store.restoreEmptyMode(.tabbed, on: other, current: first)
    #expect(!changedOccupied && !changedStale && changedInactive)
    #expect(store.session(for: sessionDisplay) == original)
    let saved = try #require(store.allSessions(for: sessionDisplay).first { $0.nativeSpaceID == second })
    #expect(saved.windowIDs.isEmpty && saved.mode == .tabbed)
    let selected = store.select(displayID: sessionDisplay, nativeSpaceID: second, defaultMode: .manual)
    #expect(selected == saved)
    let changedActive = store.restoreEmptyMode(.manual, on: other, current: second)
    #expect(changedActive)
    #expect(store.session(for: sessionDisplay)?.mode == .manual)
    #expect(store.session(for: sessionDisplay)?.revision != saved.revision)
    store.update(sessionDisplay) { $0.tabbedBaselineFrames = [window: .init(x: 20, y: 20, width: 60, height: 80)] }
    let changedRetained = store.restoreEmptyMode(.bento, on: other, current: second)
    #expect(!changedRetained)
}

@Test func restoringAnEmptyDesktopRequiresProofBeforeRetiringRemoteFocus() throws {
    var store = LayoutSessionStore()
    let current = NativeSpaceID(rawValue: 1)
    let target = SavedLayoutDesktop(displayID: sessionDisplay, spaceID: current)
    let remote = WindowID(rawValue: "remote")
    _ = store.select(displayID: sessionDisplay, nativeSpaceID: current, defaultMode: .manual)
    store.update(sessionDisplay) { $0.focusedWindowID = remote }
    let before = try #require(store.session(for: sessionDisplay))
    let missing = store.restoreEmptyMode(.bento, on: target, current: current)
    #expect(!missing && store.session(for: sessionDisplay) == before)
    let verified = store.restoreEmptyMode(.bento, on: target, current: current, verifiedElsewhere: [remote])
    #expect(verified && store.session(for: sessionDisplay)?.focusedWindowID == nil)
    store.update(sessionDisplay) { $0.windowIDs = [remote] }
    let occupied = store.restoreEmptyMode(.manual, on: target, current: current, verifiedElsewhere: [remote])
    #expect(!occupied && store.session(for: sessionDisplay)?.mode == .bento)
}

@Test func openingAndClosingWindowsUpdatesTheDisplaySessionImmediately() {
    var store = LayoutSessionStore()
    let a = WindowID(rawValue: "a")
    let b = WindowID(rawValue: "b")
    let c = WindowID(rawValue: "c")
    store.refresh(displayID: sessionDisplay, windowIDs: [a, b], focusedWindowID: a, defaultMode: .bento)
    let afterOpen = store.refresh(displayID: sessionDisplay, windowIDs: [a, b, c], focusedWindowID: c, defaultMode: .manual)
    let afterClose = store.refresh(displayID: sessionDisplay, windowIDs: [a, c], focusedWindowID: a, defaultMode: .manual)
    #expect(afterOpen.windowIDs == [a, b, c])
    #expect(afterClose.windowIDs == [a, c])
    #expect(afterClose.mode == .bento)
}

@Test func closingFloatingTabbedWindowClearsRetainedMembershipAndBaseline() throws {
    let closed = WindowID(rawValue: "closed-floating")
    let visible = WindowID(rawValue: "visible")
    let baselineOnly = WindowID(rawValue: "baseline-only")
    let frame = BTRect(x: 10, y: 20, width: 300, height: 400)
    var tabbed = TabbedLayoutState()
    tabbed.reconcile(windowIDs: [closed, visible], removed: [], focused: visible)
    tabbed.float(closed)

    var store = LayoutSessionStore()
    let original = store.refresh(
        displayID: sessionDisplay,
        windowIDs: tabbed.windowIDs,
        focusedWindowID: visible,
        defaultMode: .tabbed
    )
    var proposal = original
    proposal.tabbedState = tabbed
    proposal.windowIDs = tabbed.windowIDs
    proposal.tabbedBaselineFrames = [closed: frame, visible: frame, baselineOnly: frame]
    #expect(store.commit(proposal, replacing: original.revision) != nil)

    store.removeClosedTabbedWindow(closed)

    let retained = try #require(store.session(for: sessionDisplay))
    #expect(retained.tabbedState?.floatingWindowIDs.contains(closed) == false)
    #expect(retained.tabbedState?.windowIDs.contains(closed) == false)
    #expect(retained.tabbedBaselineFrames[closed] == nil)
    #expect(retained.tabbedBaselineFrames[baselineOnly] != nil)

    store.removeClosedTabbedWindow(baselineOnly)
    let afterBaselineCleanup = try #require(store.session(for: sessionDisplay))
    #expect(afterBaselineCleanup.tabbedBaselineFrames[baselineOnly] == nil)
}

@Test func sessionCommitRejectsAStaleCompleteProposal() throws {
    var store = LayoutSessionStore()
    let original = store.refresh(
        displayID: sessionDisplay,
        windowIDs: [WindowID(rawValue: "a")],
        focusedWindowID: nil,
        defaultMode: .bento
    )
    var staleProposal = original
    staleProposal.bentoInsertionOrder = [WindowID(rawValue: "stale")]

    store.update(sessionDisplay) {
        $0.excludedFocusWindowIDs = [WindowID(rawValue: "newer")]
    }

    #expect(store.commit(staleProposal, replacing: original.revision) == nil)
    let current = try #require(store.session(for: sessionDisplay))
    #expect(current.excludedFocusWindowIDs == [WindowID(rawValue: "newer")])
    #expect(current.bentoInsertionOrder.isEmpty)
}

@Test func unchangedSessionWritesDoNotInvalidateDeferredWork() throws {
    var store = LayoutSessionStore()
    let original = store.refresh(
        displayID: sessionDisplay,
        windowIDs: [WindowID(rawValue: "a")],
        focusedWindowID: nil,
        defaultMode: .bento
    )

    let commitResult = store.commit(original, replacing: original.revision)
    let committed = try #require(commitResult)
    #expect(committed.revision == original.revision)
    #expect(store.isCurrent(original.id, revision: original.revision, on: sessionDisplay))

    store.update(sessionDisplay) { _ in }
    #expect(store.session(for: sessionDisplay)?.revision == original.revision)
}

@Test func activationCanBeProposedWithoutPartiallyStoringMembership() throws {
    var store = LayoutSessionStore()
    let a = WindowID(rawValue: "a")
    let b = WindowID(rawValue: "b")
    let original = store.refresh(
        displayID: sessionDisplay,
        windowIDs: [a],
        focusedWindowID: a,
        defaultMode: .bento
    )

    let activation = store.activate(
        displayID: sessionDisplay,
        windowIDs: [a, b],
        focusedWindowID: b,
        defaultMode: .bento,
        reuseActiveWhenUnmatched: true,
        commitObservation: false
    )

    #expect(activation.session.windowIDs == [a, b])
    #expect(store.session(for: sessionDisplay)?.windowIDs == [a])
    #expect(store.commit(activation.session, replacing: original.revision) != nil)
    #expect(store.session(for: sessionDisplay)?.windowIDs == [a, b])
}

@Test func repairClearsRuntimeExclusionsAndWriteSuspension() {
    let visible = WindowID(rawValue: "visible")
    let neighbor = WindowID(rawValue: "neighbor")
    var session = LayoutSession(
        displayID: sessionDisplay,
        mode: .bento,
        bentoState: BentoLayoutState(floatingWindowIDs: [visible]),
        automaticallyFloatingWindowIDs: [visible],
        excludedFocusWindowIDs: [visible],
        bentoReinsertionAnchors: [
            visible: BentoReinsertionAnchor(neighborWindowID: neighbor, edge: .right)
        ],
        automaticWritesSuspended: true
    )

    session.prepareForRepair()

    #expect(!session.automaticWritesSuspended)
    #expect(session.excludedFocusWindowIDs.isEmpty)
    #expect(session.automaticallyFloatingWindowIDs.isEmpty)
    #expect(session.bentoReinsertionAnchors.isEmpty)
    #expect(!session.bentoState.floatingWindowIDs.contains(visible))
}

@Test func recoverySuspensionIsScopedToTheSessionDisplayAndUserWorkResumesIt() {
    let local = WindowID(rawValue: "local")
    let remote = WindowID(rawValue: "remote")
    let localFrame = BTRect(x: 1, y: 2, width: 300, height: 400)
    var session = LayoutSession(displayID: sessionDisplay, mode: .bento)

    session.suspendAutomaticWrites(observing: [
        WindowSnapshot(id: local, processIdentifier: 1, frame: localFrame, displayID: sessionDisplay),
        WindowSnapshot(
            id: remote,
            processIdentifier: 2,
            frame: BTRect(x: 500, y: 0, width: 300, height: 400),
            displayID: DisplayID(rawValue: "other")
        )
    ])

    #expect(session.automaticWritesSuspended)
    #expect(session.lastObservedFrames == [local: localFrame])

    session.resumeAutomaticWrites()
    #expect(!session.automaticWritesSuspended)
}

@Test func frameDriftFollowsActiveDesktopsAcrossDisplays() {
    let left = DisplayID(rawValue: "left")
    let right = DisplayID(rawValue: "right")
    let frame = BTRect(x: 0, y: 0, width: 500, height: 800)
    var store = LayoutSessionStore()
    func add(_ display: DisplayID, space: UInt64, name: String) -> WindowSnapshot {
        let id = WindowID(rawValue: name)
        store.activate(displayID: display, windowIDs: [id], focusedWindowID: id, defaultMode: .bento,
                       reuseActiveWhenUnmatched: false, nativeSpaceID: NativeSpaceID(rawValue: space))
        store.update(display) {
            $0.bentoState.insert(id, in: frame)
            $0.recordProposedFrames([id: frame])
        }
        return WindowSnapshot(id: id, processIdentifier: 1, frame: frame, displayID: display)
    }

    var inactive = add(left, space: 1, name: "inactive")
    var moved = add(left, space: 2, name: "moved")
    var resized = add(right, space: 3, name: "resized")
    var retired = add(DisplayID(rawValue: "gone"), space: 4, name: "retired")
    store.removeMissingDisplays([left, right])
    inactive.frame.origin.x += 50
    retired.frame.origin.x += 50
    moved.displayID = right
    moved.frame.origin.x += 500
    resized.frame.size.width += 1
    let windows = [inactive, retired, resized, moved]
    #expect(store.driftedManagedWindowIDs(in: windows) == [moved.id])
    #expect(store.driftedManagedWindowIDs(in: [resized]) == [])

    resized.frame.size.width += 1
    #expect(store.driftedManagedWindowIDs(in: [moved, resized]) == [moved.id, resized.id])
    store.update(right) { $0.mode = .manual }
    #expect(store.driftedManagedWindowIDs(in: [moved, resized]) == [moved.id])
}

@Test func aLoneWindowIsPlacedOnceAndThenLeftAlone() {
    var session = LayoutSession(displayID: sessionDisplay, mode: .manual)
    let empty = session.shouldApplySingleWindowPlacement(eligibleWindowCount: 0)
    let becameSolo = session.shouldApplySingleWindowPlacement(eligibleWindowCount: 1)
    let sweptAgain = session.shouldApplySingleWindowPlacement(eligibleWindowCount: 1)
    let sweptOnceMore = session.shouldApplySingleWindowPlacement(eligibleWindowCount: 1)
    #expect(!empty)
    #expect(becameSolo)
    // The later sweeps are what let a manual resize survive.
    #expect(!sweptAgain)
    #expect(!sweptOnceMore)
    #expect(session.hasAppliedSingleWindowPlacement)
}

@Test func closingBackToOneWindowPlacesItAgain() {
    var session = LayoutSession(displayID: sessionDisplay, mode: .bento)
    let firstSolo = session.shouldApplySingleWindowPlacement(eligibleWindowCount: 1)
    let secondOpened = session.shouldApplySingleWindowPlacement(eligibleWindowCount: 2)
    let reArmed = !session.hasAppliedSingleWindowPlacement
    let soloAgain = session.shouldApplySingleWindowPlacement(eligibleWindowCount: 1)
    #expect(firstSolo)
    #expect(!secondOpened)
    #expect(reArmed, "leaving one window re-arms the placement")
    #expect(soloAgain)
    #expect(session.hasAppliedSingleWindowPlacement)
}

@Test func returningToAnEarlierDesktopRestoresItsRuntimeSession() throws {
    var store = LayoutSessionStore()
    let a = WindowID(rawValue: "a")
    let a2 = WindowID(rawValue: "a2")
    let b = WindowID(rawValue: "b")
    let first = store.activate(
        displayID: sessionDisplay,
        windowIDs: [a, a2],
        focusedWindowID: a,
        defaultMode: .bento,
        reuseActiveWhenUnmatched: false
    )
    store.update(sessionDisplay) {
        $0.bentoState = BentoLayoutState(root: .partition(BentoPartition(
            axis: .vertical,
            weight: 0.68,
            first: .leaf(a),
            second: .leaf(a2)
        )))
        $0.isBentoInitialized = true
        $0.hasAppliedSingleWindowPlacement = true
        $0.lastObservedFrames = [
            a: BTRect(x: 0, y: 0, width: 680, height: 800),
            a2: BTRect(x: 680, y: 0, width: 320, height: 800),
        ]
    }
    let second = store.activate(
        displayID: sessionDisplay,
        windowIDs: [b],
        focusedWindowID: b,
        defaultMode: .manual,
        reuseActiveWhenUnmatched: false
    )
    let returned = store.activate(
        displayID: sessionDisplay,
        windowIDs: [a, a2],
        focusedWindowID: a,
        defaultMode: .manual,
        reuseActiveWhenUnmatched: false
    )

    #expect(first.wasCreated)
    #expect(second.wasCreated)
    #expect(first.session.id != second.session.id)
    #expect(returned.session.id == first.session.id)
    #expect(returned.session.mode == .bento)
    #expect(returned.session.bentoState.branches.first?.weight == 0.68)
    #expect(returned.session.lastObservedFrames[a]?.size.width == 680)
    #expect(returned.session.hasAppliedSingleWindowPlacement)
    #expect(store.allSessions(for: sessionDisplay).count == 2)
}

@Test func desktopMatchingUsesFocusThenAtLeastHalfOverlap() {
    var store = LayoutSessionStore()
    let a = WindowID(rawValue: "a"), b = WindowID(rawValue: "b"), c = WindowID(rawValue: "c")
    let first = store.activate(
        displayID: sessionDisplay,
        windowIDs: [a, b],
        focusedWindowID: a,
        defaultMode: .bento,
        reuseActiveWhenUnmatched: false
    )
    let overlap = store.activate(
        displayID: sessionDisplay,
        windowIDs: [a, b, c],
        focusedWindowID: c,
        defaultMode: .manual,
        reuseActiveWhenUnmatched: false
    )
    let focused = store.activate(
        displayID: sessionDisplay,
        windowIDs: [a, WindowID(rawValue: "x"), WindowID(rawValue: "y"), WindowID(rawValue: "z")],
        focusedWindowID: a,
        defaultMode: .manual,
        reuseActiveWhenUnmatched: false
    )

    #expect(overlap.session.id == first.session.id)
    #expect(focused.session.id == first.session.id)
    #expect(store.allSessions(for: sessionDisplay).count == 1)
}

@Test func transientSpaceMembershipNeedsTwoStableSamples() {
    let a = WindowID(rawValue: "a"), b = WindowID(rawValue: "b")
    var stabilizer = DesktopObservationStabilizer()
    let first = stabilizer.observe([sessionDisplay: [a, b]])
    let transient = stabilizer.observe([sessionDisplay: [b]])
    let stable = stabilizer.observe([sessionDisplay: [b]])
    #expect(!first)
    #expect(!transient)
    #expect(stable)
}

@Test func nativeSpaceIdentityRestoresTheExactSessionWithoutMembershipGuessing() {
    var store = LayoutSessionStore()
    let firstSpace = NativeSpaceID(rawValue: 11)
    let secondSpace = NativeSpaceID(rawValue: 22)
    let sharedWindow = WindowID(rawValue: "sticky-looking")
    let first = store.activate(
        displayID: sessionDisplay,
        windowIDs: [sharedWindow],
        focusedWindowID: sharedWindow,
        defaultMode: .bento,
        reuseActiveWhenUnmatched: false,
        nativeSpaceID: firstSpace
    )
    store.update(sessionDisplay) { $0.mode = .manual }
    let second = store.activate(
        displayID: sessionDisplay,
        windowIDs: [sharedWindow],
        focusedWindowID: sharedWindow,
        defaultMode: .bento,
        reuseActiveWhenUnmatched: false,
        nativeSpaceID: secondSpace
    )
    let returned = store.activate(
        displayID: sessionDisplay,
        windowIDs: [],
        focusedWindowID: nil,
        defaultMode: .bento,
        reuseActiveWhenUnmatched: false,
        nativeSpaceID: firstSpace
    )

    #expect(first.session.id != second.session.id)
    #expect(returned.session.id == first.session.id)
    #expect(returned.session.mode == .manual)
}

@Test func nativeSessionIdentityIncludesTheDisplay() {
    var store = LayoutSessionStore()
    let nativeSpaceID = NativeSpaceID(rawValue: 11)
    let secondDisplay = DisplayID(rawValue: "second")
    let first = store.activate(
        displayID: sessionDisplay,
        windowIDs: [],
        focusedWindowID: nil,
        defaultMode: .manual,
        reuseActiveWhenUnmatched: false,
        nativeSpaceID: nativeSpaceID
    )
    let second = store.activate(
        displayID: secondDisplay,
        windowIDs: [],
        focusedWindowID: nil,
        defaultMode: .manual,
        reuseActiveWhenUnmatched: false,
        nativeSpaceID: nativeSpaceID
    )

    #expect(first.session.id != second.session.id)
    #expect(store.session(for: sessionDisplay)?.displayID == sessionDisplay)
    #expect(store.session(for: secondDisplay)?.displayID == secondDisplay)
}

@Test func inferredFallbackCanRestoreAnExactSessionWhenNativeObservationDisappears() {
    var store = LayoutSessionStore()
    let window = WindowID(rawValue: "window")
    let exact = store.activate(
        displayID: sessionDisplay,
        windowIDs: [window],
        focusedWindowID: window,
        defaultMode: .bento,
        reuseActiveWhenUnmatched: false,
        nativeSpaceID: NativeSpaceID(rawValue: 11)
    )
    let inferred = store.activate(
        displayID: sessionDisplay,
        windowIDs: [window],
        focusedWindowID: window,
        defaultMode: .manual,
        reuseActiveWhenUnmatched: false
    )

    #expect(inferred.session.id == exact.session.id)
}

@Test func nativeTopologyPrunesOnlyConfirmedMissingExactSessions() {
    var store = LayoutSessionStore()
    let retained = NativeSpaceID(rawValue: 11)
    let removed = NativeSpaceID(rawValue: 22)
    _ = store.activate(
        displayID: sessionDisplay,
        windowIDs: [],
        focusedWindowID: nil,
        defaultMode: .manual,
        reuseActiveWhenUnmatched: false,
        nativeSpaceID: retained
    )
    _ = store.activate(
        displayID: sessionDisplay,
        windowIDs: [],
        focusedWindowID: nil,
        defaultMode: .manual,
        reuseActiveWhenUnmatched: false,
        nativeSpaceID: removed
    )
    _ = store.activate(
        displayID: sessionDisplay,
        windowIDs: [WindowID(rawValue: "fallback")],
        focusedWindowID: nil,
        defaultMode: .manual,
        reuseActiveWhenUnmatched: false
    )

    store.removeMissingNativeSpaces([sessionDisplay: [retained]])

    #expect(store.allSessions(for: sessionDisplay).contains { $0.nativeSpaceID == retained })
    #expect(!store.allSessions(for: sessionDisplay).contains { $0.nativeSpaceID == removed })
    #expect(store.allSessions(for: sessionDisplay).contains { $0.nativeSpaceID == nil })
}

@Test func nativeMembershipFloatsStickyWindowsAndPreservesUnknownMembership() {
    let current = NativeSpaceID(rawValue: 11)
    let other = NativeSpaceID(rawValue: 22)
    let currentWindow = testWindow("current", x: 0, width: 100, height: 100)
    let otherWindow = testWindow("other", x: 0, width: 100, height: 100)
    let stickyWindow = testWindow("sticky", x: 0, width: 100, height: 100)
    let unknownWindow = testWindow("unknown", x: 0, width: 100, height: 100)
    let observation = NativeDesktopObservation(
        currentSpaceByDisplay: [sessionDisplay: current],
        knownSpacesByDisplay: [sessionDisplay: [current, other]],
        windowMembership: [
            currentWindow.id: [current],
            otherWindow.id: [other],
            stickyWindow.id: [current, other],
        ]
    )

    let visible = observation.windowsOnCurrentSpaces([
        currentWindow, otherWindow, stickyWindow, unknownWindow,
    ])

    #expect(Set(visible.map(\.id)) == [currentWindow.id, stickyWindow.id, unknownWindow.id])
    #expect(visible.first(where: { $0.id == stickyWindow.id })?.isFloating == true)
    #expect(visible.first(where: { $0.id == unknownWindow.id })?.isFloating == false)
    #expect(observation.exclusiveWindowIDs(on: sessionDisplay) == [currentWindow.id])
    #expect(observation.exclusiveWindowIDs(on: DisplayID(rawValue: "missing")).isEmpty)
}

/// With separate Spaces, a window's center can lie on a display whose
/// current Space does not hold it, for example during a drag. A window on a
/// current Space is kept on that Space's display; one on a Space current on
/// no display is still removed.
@Test func nativeMembershipKeepsAWindowWhoseCenterCrossedToAnotherDisplay() {
    let first = DisplayID(rawValue: "first"), second = DisplayID(rawValue: "second")
    let firstSpace = NativeSpaceID(rawValue: 1), secondSpace = NativeSpaceID(rawValue: 2)
    let hiddenSpace = NativeSpaceID(rawValue: 3)
    var crossed = testWindow("crossed", x: 0, width: 100, height: 100)
    crossed.displayID = second
    var elsewhere = testWindow("elsewhere", x: 0, width: 100, height: 100)
    elsewhere.displayID = second
    let observation = NativeDesktopObservation(
        currentSpaceByDisplay: [first: firstSpace, second: secondSpace],
        knownSpacesByDisplay: [first: [firstSpace, hiddenSpace], second: [secondSpace]],
        windowMembership: [crossed.id: [firstSpace], elsewhere.id: [hiddenSpace]]
    )

    let visible = observation.windowsOnCurrentSpaces([crossed, elsewhere])

    #expect(visible.map(\.id) == [crossed.id])
    #expect(visible.first?.displayID == first)
    #expect(visible.first?.isFloating == false)
}

@Test func nativeFullscreenSpaceDisablesOnlyAutomaticLayout() {
    let current = NativeSpaceID(rawValue: 11)
    let observation = NativeDesktopObservation(
        currentSpaceByDisplay: [sessionDisplay: current],
        knownSpacesByDisplay: [sessionDisplay: [current]],
        fullscreenSpaceIDs: [current]
    )

    #expect(observation.isFullscreenSpace(on: sessionDisplay))
    #expect(!observation.allowsAutomaticLayout(on: sessionDisplay))
    #expect(observation.allowsAutomaticLayout(on: DisplayID(rawValue: "unknown")))
}

@Test func adopterInfersNestedGuillotineLayoutWithoutMovingFrames() throws {
    let bounds = BTRect(x: 0, y: 24, width: 1200, height: 876)
    let a = WindowID(rawValue: "a"), b = WindowID(rawValue: "b")
    let c = WindowID(rawValue: "c"), d = WindowID(rawValue: "d")
    let frames = [
        a: BTRect(x: 0, y: 24, width: 720, height: 438),
        b: BTRect(x: 0, y: 462, width: 720, height: 438),
        c: BTRect(x: 720, y: 24, width: 480, height: 350.4),
        d: BTRect(x: 720, y: 374.4, width: 480, height: 525.6),
    ]
    let adopted = try #require(BentoLayoutAdopter().adopt(frames: frames, in: bounds))
    let placements = Dictionary(uniqueKeysWithValues: adopted.placements(in: bounds).map { ($0.windowID, $0.frame) })
    #expect(frames.allSatisfy { id, frame in placements[id]?.approximatelyEquals(frame) == true })
}

@Test func adopterRejectsLayoutsWithUnexplainedEmptySpace() {
    let bounds = BTRect(x: 0, y: 0, width: 1000, height: 800)
    let frames = [
        WindowID(rawValue: "left"): BTRect(x: 0, y: 0, width: 400, height: 800),
        WindowID(rawValue: "right"): BTRect(x: 600, y: 0, width: 400, height: 800),
    ]
    #expect(BentoLayoutAdopter().adopt(frames: frames, in: bounds) == nil)
}

@Test func linkedBoundariesMergeNeighborsAndClampAsOneTransaction() throws {
    let display = DisplayID(rawValue: "display")
    var leftTop = testWindow("lt", x: 0, y: 0, width: 500, height: 400)
    var leftBottom = testWindow("lb", x: 0, y: 400, width: 500, height: 400)
    var right = testWindow("r", x: 500, y: 0, width: 500, height: 800)
    leftTop.displayID = display
    leftBottom.displayID = display
    right.displayID = display
    right.constraints.minimumSize = BTSize(width: 450, height: 80)
    let engine = LinkedResizeEngine(tolerance: 6)
    let boundaries = engine.boundaries(in: [leftTop, leftBottom, right], displayID: display)
    let boundary = try #require(boundaries.first(where: { $0.axis == .vertical }))
    #expect(boundary.beforeWindowIDs == [leftTop.id, leftBottom.id])
    #expect(boundary.afterWindowIDs == [right.id])
    #expect(boundary.hitFrame(width: 18).size.width == 18)
    let result = try #require(engine.resize(boundary: boundary, delta: 200, windows: [leftTop, leftBottom, right], bounds: BTRect(x: 0, y: 0, width: 1000, height: 800)))
    #expect(result.appliedDelta == 50)
    #expect(result.placements.first(where: { $0.windowID == right.id })?.frame.size.width == 450)
}

private func testWindow(_ id: String, x: Double, y: Double = 0, width: Double = 500, height: Double = 800) -> WindowSnapshot {
    WindowSnapshot(id: WindowID(rawValue: id), processIdentifier: 1,
        frame: BTRect(x: x, y: y, width: width, height: height), displayID: sessionDisplay)
}

@Test func degradedRecoverySuspendsStoredOwnerWithoutReplacingNewerState() throws {
    var store = LayoutSessionStore()
    let first = NativeSpaceID(rawValue: 1), second = NativeSpaceID(rawValue: 2)
    let original = store.select(displayID: sessionDisplay, nativeSpaceID: first, defaultMode: .bento)
    let window = WindowID(rawValue: "newer-window")
    let frame = BTRect(x: 50, y: 20, width: 300, height: 400)
    store.update(sessionDisplay) {
        $0.mode = .manual
        $0.windowIDs = [window]
        $0.lastObservedFrames = [window: frame]
    }
    let expected = try #require(store.session(for: sessionDisplay))
    let active = store.select(displayID: sessionDisplay, nativeSpaceID: second, defaultMode: .tabbed)
    store.suspendAutomaticWrites(sessionID: original.id, on: sessionDisplay)
    let suspended = try #require(store.allSessions(for: sessionDisplay).first { $0.id == original.id })
    #expect(suspended.revision == expected.revision + 1)
    #expect(suspended.mode == .manual)
    #expect(suspended.windowIDs == [window])
    #expect(suspended.lastObservedFrames == [window: frame])
    #expect(store.session(for: sessionDisplay) == active)
    store.suspendAutomaticWrites(sessionID: original.id, on: sessionDisplay)
    #expect(store.allSessions(for: sessionDisplay).first { $0.id == original.id } == suspended)
    store.removeMissingNativeSpaces([sessionDisplay: [second]])
    store.suspendAutomaticWrites(sessionID: original.id, on: sessionDisplay)
    #expect(store.allSessions(for: sessionDisplay) == [active])
}

@Test func minimizingTabbedWindowUpdatesInactiveSessionAndPreservesEntryFrame() throws {
    let window = WindowID(rawValue: "minimized-tab")
    let frame = BTRect(x: 10, y: 20, width: 300, height: 400)
    let a = NativeSpaceID(rawValue: 1), b = NativeSpaceID(rawValue: 2)
    var store = LayoutSessionStore()
    store.select(displayID: sessionDisplay, nativeSpaceID: a, defaultMode: .tabbed)
    store.update(sessionDisplay) {
        var state = TabbedLayoutState()
        state.reconcile(windowIDs: [window], removed: [], focused: window)
        $0.tabbedState = state
        $0.windowIDs = [window]
        $0.tabbedBaselineFrames = [window: frame]
    }
    let original = try #require(store.session(for: sessionDisplay))
    store.select(displayID: sessionDisplay, nativeSpaceID: b, defaultMode: .manual)
    store.removeMinimizedTabbedWindow(window)
    let minimized = try #require(store.allSessions(for: sessionDisplay).first { $0.id == original.id })
    #expect(minimized.tabbedState?.windowIDs.isEmpty == true)
    #expect(minimized.windowIDs.isEmpty)
    #expect(minimized.tabbedBaselineFrames[window] == frame)
    #expect(minimized.revision > original.revision)
    store.removeMinimizedTabbedWindow(window)
    #expect(store.allSessions(for: sessionDisplay).first { $0.id == original.id }?.revision == minimized.revision)
    store.removeClosedTabbedWindow(window)
    #expect(store.allSessions(for: sessionDisplay).first { $0.id == original.id }?.tabbedBaselineFrames[window] == nil)
    #expect(store.session(for: sessionDisplay)?.nativeSpaceID == b)
}
