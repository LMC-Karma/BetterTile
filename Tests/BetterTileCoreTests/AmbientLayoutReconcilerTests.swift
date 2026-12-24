import Testing
@testable import BetterTileCore

private let ambientDisplayID = DisplayID(rawValue: "ambient")
private let ambientBounds = BTRect(x: 0, y: 0, width: 1_200, height: 800)
private let ambientDisplay = DisplaySnapshot(
    id: ambientDisplayID,
    frame: ambientBounds,
    visibleFrame: ambientBounds
)

private func ambientWindow(_ name: String, frame: BTRect) -> WindowSnapshot {
    WindowSnapshot(
        id: WindowID(rawValue: name),
        processIdentifier: 1,
        frame: frame,
        displayID: ambientDisplayID
    )
}

private func ambientObservation(
    windows: [WindowSnapshot],
    display: DisplaySnapshot = ambientDisplay,
    wasCreated: Bool = false,
    previousWindowIDs: Set<WindowID>? = nil,
    isDesktopTransition: Bool = false,
    confirmedGone: Set<WindowID> = [],
    confirmedMinimized: Set<WindowID> = [],
    knownSpaceWindowIDs: Set<WindowID> = []
) -> AmbientLayoutObservation {
    AmbientLayoutObservation(
        display: display,
        windows: windows,
        wasCreated: wasCreated,
        previousWindowIDs: previousWindowIDs ?? Set(windows.map(\.id)),
        isDesktopTransition: isDesktopTransition,
        confirmedGone: confirmedGone,
        confirmedMinimized: confirmedMinimized,
        knownSpaceWindowIDs: knownSpaceWindowIDs
    )
}

private func ambientReconciler(
    singleWindowPlacement: WindowAction? = nil
) -> AmbientLayoutReconciler {
    AmbientLayoutReconciler(
        paneGap: 0,
        adjacencyTolerance: 6,
        singleWindowPlacement: singleWindowPlacement
    )
}

private func horizontalPaneState(_ windows: [WindowSnapshot]) -> BentoLayoutState {
    BentoLayoutState(root: .partition(BentoPartition(
        axis: .vertical,
        children: windows.map { .leaf($0.id) }
    )))
}

private let ambientLeft = ambientWindow(
    "left",
    frame: BTRect(x: 0, y: 0, width: 600, height: 800)
)
private let ambientRight = ambientWindow(
    "right",
    frame: BTRect(x: 600, y: 0, width: 600, height: 800)
)
private let ambientThird = ambientWindow(
    "third",
    frame: BTRect(x: 800, y: 0, width: 400, height: 800)
)

@Test func aNewAdoptableDesktopInitializesWithoutWritingFrames() throws {
    let windows = [ambientLeft, ambientRight]
    let session = LayoutSession(
        displayID: ambientDisplayID,
        mode: .bento,
        windowIDs: Set(windows.map(\.id))
    )

    let transition = ambientReconciler().transition(
        session: session,
        observation: ambientObservation(windows: windows, wasCreated: true, previousWindowIDs: [])
    )

    guard case let .observe(updated) = transition else {
        Issue.record("An adoptable new desktop must not move its windows")
        return
    }
    #expect(updated.isBentoInitialized)
    #expect(Set(updated.bentoState.root?.windowIDs ?? []) == Set(windows.map(\.id)))
    #expect(updated.bentoInsertionOrder == windows.map(\.id).sorted())
    #expect(updated.automaticallyFloatingWindowIDs.isEmpty)
    #expect(updated.bentoReinsertionAnchors.isEmpty)
}

@Test func aNewNonAdoptableDesktopAppliesTheCanonicalLayout() throws {
    let overlapping = [
        ambientWindow("a", frame: ambientBounds),
        ambientWindow("b", frame: ambientBounds),
    ]
    let session = LayoutSession(
        displayID: ambientDisplayID,
        mode: .bento,
        windowIDs: Set(overlapping.map(\.id))
    )

    let transition = ambientReconciler().transition(
        session: session,
        observation: ambientObservation(windows: overlapping, wasCreated: true, previousWindowIDs: [])
    )

    guard case let .applyLayout(updated, placements, settleWorkArea) = transition else {
        Issue.record("A non-adoptable desktop must receive a canonical layout")
        return
    }
    #expect(updated.isBentoInitialized)
    #expect(Set(placements.map(\.windowID)) == Set(overlapping.map(\.id)))
    #expect(settleWorkArea == nil)
}

@Test func theSingleWindowLatchFiresOnceAndRearmsAfterMembershipChanges() throws {
    let solo = ambientWindow("solo", frame: BTRect(x: 100, y: 100, width: 500, height: 400))
    let peer = ambientWindow("peer", frame: BTRect(x: 600, y: 0, width: 600, height: 800))
    let reconciler = ambientReconciler(singleWindowPlacement: .maximize)
    // Only Adaptive places a lone window, so the latch runs there.
    let initial = LayoutSession(displayID: ambientDisplayID, mode: .bento, windowIDs: [solo.id])

    let first = reconciler.transition(
        session: initial,
        observation: ambientObservation(windows: [solo], wasCreated: true, previousWindowIDs: [])
    )
    guard case let .placeSingleWindow(firstSession, _) = first else {
        Issue.record("The first single-window observation must place the window")
        return
    }

    let second = reconciler.transition(
        session: firstSession,
        observation: ambientObservation(windows: [solo])
    )
    guard case let .observe(secondSession) = second else {
        Issue.record("An unchanged single-window observation must not place it again")
        return
    }

    var twoWindowSession = secondSession
    twoWindowSession.windowIDs = [solo.id, peer.id]
    let rearmed = reconciler.transition(
        session: twoWindowSession,
        observation: ambientObservation(windows: [solo, peer], previousWindowIDs: [solo.id])
    ).session
    #expect(!rearmed.hasAppliedSingleWindowPlacement)

    var soloAgain = rearmed
    soloAgain.windowIDs = [solo.id]
    let final = reconciler.transition(
        session: soloAgain,
        observation: ambientObservation(windows: [solo], previousWindowIDs: [solo.id, peer.id],
                                        confirmedGone: [peer.id])
    )
    guard case .placeSingleWindow = final else {
        Issue.record("Returning to one window must fire the rearmed latch")
        return
    }
}

@Test func suspendedBentoWritesLeaveTheTreeUntouchedAndRearmTheLatch() throws {
    let windows = [ambientLeft, ambientRight]
    let state = horizontalPaneState(windows)
    let session = LayoutSession(
        displayID: ambientDisplayID,
        mode: .bento,
        bentoState: state,
        windowIDs: Set(windows.map(\.id)),
        bentoInsertionOrder: windows.map(\.id),
        hasAppliedSingleWindowPlacement: true,
        automaticWritesSuspended: true
    )

    let transition = ambientReconciler().transition(
        session: session,
        observation: ambientObservation(windows: windows, confirmedGone: [ambientRight.id])
    )

    guard case let .observe(updated) = transition else {
        Issue.record("Suspended Bento writes must remain bookkeeping-only")
        return
    }
    #expect(updated.bentoState == state)
    #expect(!updated.hasAppliedSingleWindowPlacement)
}

@Test(arguments: BentoNewWindowSide.allCases)
func aKnownDesktopTransitionKeepsItsBentoTreeReadOnly(side: BentoNewWindowSide) throws {
    let state = horizontalPaneState([ambientLeft, ambientRight])
    let session = LayoutSession(
        displayID: ambientDisplayID,
        mode: .bento,
        bentoState: state,
        windowIDs: [ambientLeft.id],
        bentoInsertionOrder: [ambientLeft.id, ambientRight.id]
    )

    var reconciler = ambientReconciler()
    reconciler.newWindowSide = side
    let transition = reconciler.transition(
        session: session,
        observation: ambientObservation(
            windows: [ambientLeft],
            previousWindowIDs: [ambientLeft.id, ambientRight.id],
            isDesktopTransition: true,
            confirmedMinimized: [ambientRight.id]
        )
    )

    guard case let .observe(updated) = transition else {
        Issue.record("A known desktop transition must not rewrite its Bento tree")
        return
    }
    #expect(updated.bentoState == state)
    #expect(updated.bentoReinsertionAnchors.isEmpty)
}

@Test(arguments: [false, true], [false, true])
func aTemporarilyMissingBentoPeerDoesNotMaximizeTheRemainingWindow(knownMember: Bool, minimized: Bool) {
    let all = [ambientLeft, ambientRight]
    var session = LayoutSession(
        displayID: ambientDisplayID,
        mode: .bento,
        bentoState: horizontalPaneState(all),
        windowIDs: [ambientLeft.id],
        bentoInsertionOrder: all.map(\.id),
        lastWorkArea: ambientBounds
    )
    let reconciler = ambientReconciler(singleWindowPlacement: .maximize)
    let budget = knownMember ? session.presence.toleratedMembershipOnlyAbsences : session.presence.toleratedAbsences
    for _ in 0..<budget {
        let transition = reconciler.transition(
            session: session,
            observation: ambientObservation(
                windows: [ambientLeft], previousWindowIDs: Set(all.map(\.id)),
                knownSpaceWindowIDs: knownMember ? Set(all.map(\.id)) : []
            )
        )
        guard case let .observe(updated) = transition else {
            Issue.record("Keep the missing peer's pane instead of maximizing its neighbor")
            return
        }
        #expect(!updated.hasAppliedSingleWindowPlacement)
        session = updated
    }
    let removed = reconciler.transition(
        session: session,
        observation: ambientObservation(
            windows: [ambientLeft],
            confirmedGone: minimized ? [] : [ambientRight.id],
            confirmedMinimized: minimized ? [ambientRight.id] : [],
            knownSpaceWindowIDs: knownMember ? Set(all.map(\.id)) : []
        )
    )
    guard case let .placeSingleWindow(updated, placement) = removed else {
        Issue.record("A confirmed closure must still place the remaining window")
        return
    }
    #expect(placement.frame == ambientBounds)
    #expect(updated.hasAppliedSingleWindowPlacement)
}

/// "When a desktop has one window" applies only in Adaptive. Manual, and the legacy Linked mode it
/// stands for, leave a lone window where it is and keep the latch armed for a later switch.
/// Tabbed sessions are reconciled elsewhere and fill their panes.
@Test func manualAndLinkedModesLeaveALoneWindowAlone() throws {
    let window = ambientWindow("solo", frame: BTRect(x: 100, y: 100, width: 500, height: 400))
    let reconciler = ambientReconciler(singleWindowPlacement: .maximize)

    for mode in [LayoutMode.manual, .linked] {
        for wasCreated in [true, false] {
            let session = LayoutSession(displayID: ambientDisplayID, mode: mode, windowIDs: [window.id])
            let transition = reconciler.transition(
                session: session,
                observation: ambientObservation(windows: [window], wasCreated: wasCreated, previousWindowIDs: [])
            )
            guard case let .observe(observed) = transition else {
                Issue.record("\(mode) mode placed a lone window (wasCreated: \(wasCreated))")
                continue
            }
            #expect(!observed.hasAppliedSingleWindowPlacement, "\(mode) must not spend the latch")
        }
    }
}

@Test func aDirectLayoutCauseReachesAnExactNoWriteFixedPoint() throws {
    let windows = [
        ambientWindow("a", frame: ambientBounds),
        ambientWindow("b", frame: ambientBounds),
    ]
    let session = LayoutSession(
        displayID: ambientDisplayID,
        mode: .bento,
        windowIDs: Set(windows.map(\.id))
    )
    let reconciler = ambientReconciler()

    let first = reconciler.transition(
        session: session,
        observation: ambientObservation(windows: windows)
    )
    guard case let .applyLayout(firstSession, _, _) = first else {
        Issue.record("The initial cause must produce a layout")
        return
    }
    let second = reconciler.transition(
        session: firstSession,
        observation: ambientObservation(windows: windows)
    )
    guard case let .observe(secondSession) = second else {
        Issue.record("The same stable facts must not produce a second write")
        return
    }
    #expect(secondSession == firstSession)
}

@Test func inferredAbsenceConvergesAfterItsBoundedCorroboration() throws {
    let all = [ambientLeft, ambientRight, ambientThird]
    let visible = [ambientLeft, ambientRight]
    var session = LayoutSession(
        displayID: ambientDisplayID,
        mode: .bento,
        bentoState: horizontalPaneState(all),
        windowIDs: Set(visible.map(\.id)),
        bentoInsertionOrder: all.map(\.id),
        lastWorkArea: ambientBounds
    )
    let reconciler = ambientReconciler()

    let first = reconciler.transition(
        session: session,
        observation: ambientObservation(
            windows: visible,
            previousWindowIDs: Set(all.map(\.id))
        )
    )
    guard case let .observe(firstSession) = first else {
        Issue.record("An unconfirmed absence must keep the existing layout without writing")
        return
    }
    #expect(firstSession.presence.pending[ambientThird.id] == 1)

    session = firstSession
    let second = reconciler.transition(
        session: session,
        observation: ambientObservation(windows: visible)
    )
    guard case let .observe(secondSession) = second else {
        Issue.record("The second corroborating miss changes bookkeeping without writing")
        return
    }
    #expect(secondSession.presence.pending[ambientThird.id] == 2)

    let third = reconciler.transition(
        session: secondSession,
        observation: ambientObservation(windows: visible)
    )
    guard case let .applyLayout(thirdSession, _, _) = third else {
        Issue.record("The bounded final miss must remove the pane and apply once")
        return
    }
    #expect(thirdSession.bentoState.root?.windowIDs.contains(ambientThird.id) == false)

    let stable = reconciler.transition(
        session: thirdSession,
        observation: ambientObservation(windows: visible)
    )
    guard case let .observe(stableSession) = stable else {
        Issue.record("The reconciled absence must reach a no-write fixed point")
        return
    }
    #expect(stableSession == thirdSession)
}

/// The work area changes and changes back before the first layout settles,
/// as when a display or Dock change is undone quickly. The windows already
/// moved for the first change, so the change back must lay them out again.
@Test func aWorkAreaThatChangesBackBeforeSettlingIsAppliedAgain() throws {
    let windows = [ambientLeft, ambientRight]
    let smaller = BTRect(x: 0, y: 0, width: 1_200, height: 720)
    let session = LayoutSession(
        displayID: ambientDisplayID,
        mode: .bento,
        bentoState: horizontalPaneState(windows),
        windowIDs: Set(windows.map(\.id)),
        bentoInsertionOrder: windows.map(\.id),
        lastWorkArea: ambientBounds
    )
    let reconciler = ambientReconciler()
    let shrink = reconciler.transition(
        session: session,
        observation: ambientObservation(
            windows: windows,
            display: DisplaySnapshot(id: ambientDisplayID, frame: ambientBounds, visibleFrame: smaller)
        )
    )
    guard case let .applyLayout(shrunk, placements, _) = shrink else {
        Issue.record("A smaller work area must apply the layout")
        return
    }
    let moved = windows.map { window in
        var window = window
        window.frame = placements.first { $0.windowID == window.id }?.frame ?? window.frame
        return window
    }

    let back = reconciler.transition(session: shrunk, observation: ambientObservation(windows: moved))
    guard case let .applyLayout(_, restored, _) = back else {
        Issue.record("The work area changed back, so the windows must be laid out for it again")
        return
    }
    #expect(restored.allSatisfy { $0.frame.maxY == ambientBounds.maxY })
}

@Test func savedLayoutFlowAmbientSweepKeepsSavedGapUntilExplicitRelayout() {
    let windows = [ambientLeft, ambientRight]
    var state = horizontalPaneState(windows)
    state.metrics.paneGap = 8
    var session = LayoutSession(displayID: ambientDisplayID, mode: .bento, bentoState: state,
        windowIDs: Set(windows.map(\.id)), bentoInsertionOrder: windows.map(\.id),
        hasAppliedSingleWindowPlacement: true)
    session.savedLayoutPaneGap = 8
    var observation = ambientObservation(windows: windows)
    let ordinary = ambientReconciler().transition(session: session, observation: observation)
    #expect(ordinary.session.bentoState.metrics.paneGap == 8)
    observation.requestsRelayout = true
    let explicit = ambientReconciler().transition(session: session, observation: observation)
    #expect(explicit.session.bentoState.metrics.paneGap == 0)
    #expect(explicit.session.savedLayoutPaneGap == nil)
    session.prepareForRepair()
    #expect(session.savedLayoutPaneGap == nil)
    observation.requestsRelayout = false
    let ordinarySession = ambientReconciler().transition(session: session, observation: observation)
    #expect(ordinarySession.session.bentoState.metrics.paneGap == 0)
}

/// Right, known by desktop membership, has a partial run of timed misses. The
/// user leaves for more than the minimum membership time and returns. The
/// desktop-transition observation keeps the tree read-only, and it restarts
/// the absence tally, whether it sees Right again or not. Then a dense run of
/// misses starts. The new run needs its full count of misses and its full
/// minimum time; the old count and start time must not finish it.
@Test(arguments: [true, false])
func aDesktopTransitionRestartsTheAbsenceRunOfAMissingPane(observedOnReturn: Bool) throws {
    let all = [ambientLeft, ambientRight]
    let members = Set(all.map(\.id))
    var session = LayoutSession(
        displayID: ambientDisplayID,
        mode: .bento,
        bentoState: horizontalPaneState(all),
        windowIDs: members,
        bentoInsertionOrder: all.map(\.id),
        lastWorkArea: ambientBounds
    )
    let reconciler = ambientReconciler()
    let start = ContinuousClock.now // real-time: base instant only; every observation uses fixed offsets
    func observe(_ windows: [WindowSnapshot], at offset: Duration, transition: Bool = false) -> LayoutSession {
        var observation = ambientObservation(
            windows: windows, isDesktopTransition: transition, knownSpaceWindowIDs: members)
        observation.now = start + offset
        return reconciler.transition(session: session, observation: observation).session
    }
    let budget = session.presence.toleratedMembershipOnlyAbsences
    for index in 0..<budget {
        session = observe([ambientLeft], at: .milliseconds(100 * index))
    }
    try #require(session.presence.pending[ambientRight.id] == budget)
    try #require(session.presence.membershipOnlyAbsenceStarts[ambientRight.id] == start)

    let tree = session.bentoState
    session = observe(observedOnReturn ? all : [ambientLeft], at: .seconds(2), transition: true)
    #expect(session.bentoState == tree, "the transition keeps the tree read-only")
    #expect(session.presence.pending.isEmpty)
    #expect(session.presence.membershipOnlyAbsenceStarts.isEmpty)

    let runStart = Duration.milliseconds(2_100)
    var misses = 0
    var removedAt: Duration?
    while removedAt == nil, misses < 40 {
        let offset = runStart + .milliseconds(90 * misses)
        session = observe([ambientLeft], at: offset)
        misses += 1
        if session.bentoState.root?.windowIDs == [ambientLeft.id] { removedAt = offset }
    }
    let removal = try #require(removedAt, "the new run must still remove the pane")
    #expect(misses > budget, "the new run gets its full count")
    #expect(removal - runStart >= session.presence.minimumMembershipOnlyAbsence,
            "the new run gets its full minimum time")
}
