import BetterTileCore
import Testing

struct WindowInventoryTests {
    private let display = DisplayID(rawValue: "display")
    private let home = NativeSpaceID(rawValue: 1)
    private let away = NativeSpaceID(rawValue: 2)
    private let selected = WindowID(rawValue: "42:1:1")
    private let neighbor = WindowID(rawValue: "42:1:2")

    @Test func firstVisitRequiresAnAccessibilityWindowBeforeFocusOrDestructiveActions() throws {
        func read(_ revision: UInt64, current: NativeSpaceID, awaitingAX: Bool) -> WindowInventory {
            let local = current == away
            return WindowInventory(revision: revision, verifiedWindows: [window(selected)],
                visibleWindowIDs: local ? [selected] : [], confirmedOffscreenIDs: local ? [] : [selected],
                visitOnlyIDs: awaitingAX ? [selected] : [], desktop: desktop(current, membership: [away]))
        }
        let source = read(1, current: home, awaitingAX: true)
        let row = try #require(source.rows.first)
        #expect(row.location == .remote && row.canShowPicture && !row.canCloseOrMinimize)
        #expect(source.resolve(selected, in: read(2, current: home, awaitingAX: true))
            == .visitAndRecheck(displayID: display, spaceID: away))
        let unverified = read(3, current: away, awaitingAX: true)
        #expect(source.resolve(selected, in: unverified, afterVisit: true) == .cancel)
        #expect(source.resolve(selected, in: read(4, current: away, awaitingAX: false), afterVisit: true) == .focus(selected))
    }

    private func window(_ id: WindowID) -> WindowSnapshot {
        WindowSnapshot(
            id: id, processIdentifier: 42, bundleIdentifier: "test.editor", title: "Untitled",
            frame: BTRect(x: 0, y: 0, width: 400, height: 400), displayID: display
        )
    }

    private func desktop(_ current: NativeSpaceID, membership: Set<NativeSpaceID>) -> NativeDesktopObservation {
        NativeDesktopObservation(
            currentSpaceByDisplay: [display: current],
            knownSpacesByDisplay: [display: [home, away]],
            windowMembership: [selected: membership]
        )
    }

    private func inventory(
        _ revision: UInt64, _ windows: [WindowSnapshot], visible: Set<WindowID> = [],
        desktop: NativeDesktopObservation? = nil, sessions: LayoutSessionStore = LayoutSessionStore()
    ) -> WindowInventory {
        WindowInventory(
            revision: revision, verifiedWindows: windows, visibleWindowIDs: visible,
            desktop: desktop, sessions: sessions
        )
    }

    @Test func closeRequiresOnScreenEvidenceEvenOnTheCurrentDesktop() {
        var a = window(selected)
        let observation = desktop(home, membership: [home])
        #expect(inventory(1, [a], desktop: observation).rows.first?.canCloseOrMinimize == false)
        #expect(inventory(2, [a], visible: [selected], desktop: observation).rows.first?.canCloseOrMinimize == true)
        a.isFullScreen = true
        #expect(inventory(3, [a], visible: [selected], desktop: observation).rows.first?.canCloseOrMinimize == false)
    }

    @Test func publicFallbackOffersSwitchingWithoutUnverifiableActionButtons() {
        let item = window(selected)
        let source = WindowInventory(revision: 1, verifiedWindows: [item], visibleWindowIDs: [selected], hasExactVisibility: false)
        let current = WindowInventory(revision: 2, verifiedWindows: [item], visibleWindowIDs: [selected], hasExactVisibility: false)
        #expect(source.rows.first?.canCloseOrMinimize == false)
        #expect(source.resolve(selected, in: current) == .focus(selected))
    }

    @Test func remoteButtonsNeedAnExactOffscreenOwnerOnOneOtherDesktop() {
        let a = window(selected)
        func offered(_ observation: NativeDesktopObservation?, onScreen: Bool = false, confirmed: Bool = true) -> Bool {
            let snapshot = WindowInventory(revision: 1, verifiedWindows: [a],
                visibleWindowIDs: onScreen ? [selected] : [], confirmedOffscreenIDs: confirmed ? [selected] : [],
                desktop: observation)
            return snapshot.rows.first?.canCloseOrMinimize == true
        }
        let remote = desktop(home, membership: [away])
        #expect(offered(remote))
        #expect(!offered(remote, confirmed: false))
        #expect(!offered(remote, onScreen: true))
        #expect(!offered(nil))
        #expect(!offered(desktop(home, membership: [])))
        #expect(!offered(desktop(home, membership: [home, away])))
        var fullScreen = remote
        fullScreen.fullscreenSpaceIDs = [away]
        #expect(!offered(fullScreen))
    }

    @Test func sameAppAndTitleKeepDistinctRowsInObservedOrder() {
        let a = window(selected), b = window(neighbor)
        let shown = inventory(1, [b, a, b], visible: [selected, neighbor])
        #expect(shown.rows.map(\.id) == [neighbor, selected])
        var renamed = a
        renamed.title = "Edited"
        let fresh = inventory(2, [renamed, b], visible: [selected, neighbor])
        #expect(shown.resolve(selected, in: fresh) == .focus(selected))
        #expect(shown.resolve(selected, in: shown) == .cancel)
        #expect(fresh.resolve(selected, in: shown) == .cancel)
        #expect(shown.resolve(selected, in: inventory(2, [b], visible: [neighbor])) == .cancel)
    }

    @Test func reusedProcessOrConflictingOwnersCannotClaimTheSelection() {
        let a = window(selected)
        let shown = inventory(1, [a], visible: [selected])
        var relaunched = a, otherProcess = a, otherApp = a, moved = a
        relaunched.id = WindowID(rawValue: "42:2:1")
        otherProcess.processIdentifier = 100
        otherApp.bundleIdentifier = "test.other"
        moved.displayID = DisplayID(rawValue: "second")
        for replacement in [relaunched, otherProcess, otherApp, moved] {
            let fresh = inventory(2, [replacement], visible: [replacement.id])
            #expect(shown.resolve(selected, in: fresh) == .cancel)
        }
        #expect(inventory(1, [a, otherApp, a, window(neighbor)]).rows.map(\.id) == [neighbor])
    }

    @Test func visitRechecksTheExactTabOnTheDestination() {
        let a = window(selected), b = window(neighbor)
        var sessions = LayoutSessionStore()
        sessions.select(displayID: display, nativeSpaceID: away, defaultMode: .tabbed)
        var tabs = TabbedLayoutState()
        tabs.reconcile(windowIDs: [selected, neighbor], removed: [], focused: neighbor)
        sessions.update(display) {
            $0.tabbedState = tabs
            $0.windowIDs = tabs.windowIDs
        }
        sessions.select(displayID: display, nativeSpaceID: home, defaultMode: .manual)
        let before = desktop(home, membership: [away])
        let shown = inventory(1, [a], desktop: before, sessions: sessions)
        #expect(shown.rows.map(\.id) == [selected])
        #expect(shown.rows.first?.isHiddenTab == true)
        let checked = inventory(2, [a], desktop: before, sessions: sessions)
        #expect(shown.resolve(selected, in: checked) == .visitAndRecheck(displayID: display, spaceID: away))
        #expect(checked.resolve(selected, in: inventory(3, [a], desktop: before, sessions: sessions),
                                afterVisit: true) == .cancel)

        let arrived = desktop(away, membership: [away])
        let unsettled = inventory(3, [a], desktop: arrived, sessions: sessions)
        #expect(checked.resolve(selected, in: unsettled, afterVisit: true) == .cancel)
        sessions.select(displayID: display, nativeSpaceID: away, defaultMode: .tabbed)
        let fresh = inventory(4, [b, a], visible: [neighbor], desktop: arrived, sessions: sessions)
        #expect(checked.resolve(selected, in: fresh, afterVisit: true) == .selectTab(selected))
        #expect(checked.resolve(selected, in: fresh) == .cancel)
        let closed = inventory(4, [b], visible: [neighbor], desktop: arrived, sessions: sessions)
        #expect(checked.resolve(selected, in: closed, afterVisit: true) == .cancel)
        let moved = inventory(4, [a], desktop: desktop(away, membership: [home]), sessions: sessions)
        #expect(checked.resolve(selected, in: moved, afterVisit: true) == .cancel)
    }

    @Test func visibleEvidenceIsRequiredWithoutExclusiveMembership() {
        let a = window(selected)
        for observation in [nil, desktop(home, membership: []), desktop(home, membership: [home, away])] {
            let unknown = inventory(1, [a], desktop: observation)
            #expect(unknown.rows.first?.location == .unknown)
            #expect(unknown.resolve(selected, in: inventory(2, [a], desktop: observation)) == .manual)
            let visible = inventory(1, [a, a], visible: [selected], desktop: observation)
            let fresh = inventory(2, [a], visible: [selected], desktop: observation)
            #expect(visible.rows.count == 1)
            #expect(visible.resolve(selected, in: fresh) == .focus(selected))
        }
    }

    @Test func inferredDesktopMustStillOwnTheHiddenTab() {
        let a = window(selected)
        var sessions = LayoutSessionStore()
        sessions.refresh(displayID: display, windowIDs: [selected, neighbor],
                         focusedWindowID: neighbor, defaultMode: .tabbed)
        var tabs = TabbedLayoutState()
        tabs.reconcile(windowIDs: [selected, neighbor], removed: [], focused: neighbor)
        sessions.update(display) { $0.tabbedState = tabs }
        let shown = inventory(1, [a], visible: [selected], sessions: sessions)
        let checked = inventory(2, [a], visible: [selected], sessions: sessions)
        #expect(shown.resolve(selected, in: checked) == .selectTab(selected))

        var replacement = LayoutSessionStore()
        replacement.refresh(displayID: display, windowIDs: [selected], focusedWindowID: selected, defaultMode: .manual)
        let stale = inventory(2, [a], visible: [selected], sessions: replacement)
        #expect(shown.resolve(selected, in: stale) == .cancel)
    }

    @Test func uncertainSpaceNeverAuthorizesAVisit() {
        let a = window(selected)
        let unknown = NativeSpaceID(rawValue: 99)
        for spaces: Set<NativeSpaceID> in [[unknown], [away, unknown], [away]] {
            let observation = desktop(home, membership: spaces)
            // A window reported on screen and exclusively elsewhere is contradictory.
            let visible: Set<WindowID> = spaces == [away] ? [selected] : []
            let shown = inventory(1, [a], visible: visible, desktop: observation)
            let fresh = inventory(2, [a], visible: visible, desktop: observation)
            #expect(shown.resolve(selected, in: fresh) == .manual)
        }
    }

    @Test func unavailableWindowsStayListedWithoutAutomaticActions() {
        let a = window(selected)
        var minimized = a, hidden = a, fullscreen = a
        minimized.isMinimized = true
        hidden.isHidden = true
        fullscreen.isFullScreen = true
        let remote = desktop(home, membership: [away])
        for window in [minimized, hidden, fullscreen] {
            let fresh = inventory(2, [window], desktop: remote)
            #expect(fresh.rows.map(\.id) == [selected])
            #expect(inventory(1, [a], desktop: remote).resolve(selected, in: fresh) == .manual)
        }
        var nativeFullscreen = remote
        nativeFullscreen.fullscreenSpaceIDs = [away]
        let fresh = inventory(2, [a], desktop: nativeFullscreen)
        #expect(fresh.rows.first?.isFullScreen == true)
        #expect(inventory(1, [a], desktop: remote).resolve(selected, in: fresh) == .manual)
    }

    @Test func nativeSpaceOwnsAWindowAcrossADisplayBoundary() {
        let second = DisplayID(rawValue: "second")
        let observation = NativeDesktopObservation(
            currentSpaceByDisplay: [display: home, second: away],
            knownSpacesByDisplay: [display: [home], second: [away]],
            windowMembership: [selected: [away]]
        )
        let shown = inventory(1, [window(selected)], desktop: observation)
        #expect(shown.rows.first?.displayID == second)
        #expect(shown.rows.first?.location == .visible)
        let fresh = inventory(2, [window(selected)], desktop: observation)
        #expect(shown.resolve(selected, in: fresh) == .focus(selected))
    }

    @Test func globalSpaceUsesTheWindowDisplayOnlyWhenDisplaysAgree() {
        let second = DisplayID(rawValue: "second")
        var observation = NativeDesktopObservation(
            currentSpaceByDisplay: [display: home, second: home],
            knownSpacesByDisplay: [display: [home, away], second: [home, away]],
            windowMembership: [selected: [away]]
        )
        let shown = inventory(1, [window(selected)], desktop: observation)
        let fresh = inventory(2, [window(selected)], desktop: observation)
        #expect(shown.resolve(selected, in: fresh) == .visitAndRecheck(displayID: display, spaceID: away))
        observation.currentSpaceByDisplay[second] = away
        let conflicting = inventory(2, [window(selected)], desktop: observation)
        #expect(shown.resolve(selected, in: conflicting) == .manual)
    }
}
