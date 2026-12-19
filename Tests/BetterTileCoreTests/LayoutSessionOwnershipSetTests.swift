import Testing
@testable import BetterTileCore

/// Cleanup asks the store once for a set of owners instead of asking once per
/// entry. The set must give the same answer as the per-entry lookups it
/// replaces, for every kind of desktop.
struct LayoutSessionOwnershipSetTests {
    @Test func storedBentoWindowsRequireAnActiveDisplay() {
        var store = LayoutSessionStore()
        let left = DisplayID(rawValue: "left")
        let right = DisplayID(rawValue: "right")
        let shared = WindowID(rawValue: "shared")
        let first = WindowID(rawValue: "first")
        let second = WindowID(rawValue: "second")
        let other = WindowID(rawValue: "other")

        func add(_ display: DisplayID, space: UInt64, tiled: WindowID) {
            store.select(displayID: display, nativeSpaceID: .init(rawValue: space), defaultMode: .bento)
            store.update(display) { session in
                session.bentoState.root = .leaf(tiled)
                session.bentoState.floatingWindowIDs = [shared]
            }
        }

        #expect(store.bentoWindowIDsOnActiveDisplays.isEmpty)
        add(left, space: 1, tiled: first)
        add(left, space: 2, tiled: second)
        add(right, space: 3, tiled: other)
        #expect(store.bentoWindowIDsOnActiveDisplays.sorted() == [first, second, other, shared, shared, shared].sorted())

        // The first Space is still stored but this display has no active desktop.
        store.removeMissingNativeSpaces([left: [.init(rawValue: 1)]])
        #expect(store.session(for: left) == nil)
        #expect(store.allSessions(for: left).count == 1)
        #expect(store.bentoWindowIDsOnActiveDisplays.sorted() == [other, shared].sorted())

        store.select(displayID: left, nativeSpaceID: .init(rawValue: 1), defaultMode: .bento)
        store.removeMissingDisplays([left])
        #expect(!store.retiredSessions.isEmpty)
        #expect(store.bentoWindowIDsOnActiveDisplays.sorted() == [first, shared].sorted())
    }

    @Test func ownerSetsMatchThePerEntryAnswers() throws {
        var store = LayoutSessionStore()
        var ids: [DesktopSessionID] = []
        var desktops: [SavedLayoutDesktop] = []
        func add(_ display: String, space: UInt64?, window: String) {
            let displayID = DisplayID(rawValue: display)
            let id = WindowID(rawValue: window)
            let session = store.activate(displayID: displayID, windowIDs: [id], focusedWindowID: id,
                defaultMode: .bento, reuseActiveWhenUnmatched: false,
                nativeSpaceID: space.map { NativeSpaceID(rawValue: $0) }).session
            ids.append(session.id)
            if let space { desktops.append(.init(displayID: displayID, spaceID: .init(rawValue: space))) }
        }
        // 33 retired desktops: the oldest falls off the 32-entry list.
        for index in 1...33 { add("evicted-\(index)", space: UInt64(100 + index), window: "e-\(index)") }
        store.removeMissingDisplays([])
        // Stored: active and inactive native desktops, an inferred desktop, and
        // desktops on a display that is absent but not removed (a display hold).
        add("connected", space: nil, window: "inferred")
        add("connected", space: 1, window: "first")
        add("connected", space: 2, window: "second")
        add("absent", space: 3, window: "absent")
        // Retired, and retired then forgotten when its only window closes.
        add("unplugged", space: 4, window: "retired-a")
        add("unplugged", space: 5, window: "retired-b")
        add("forgotten", space: 6, window: "forgotten")
        store.removeMissingDisplays([.init(rawValue: "connected"), .init(rawValue: "absent")])
        store.removeClosedTabbedWindow(.init(rawValue: "forgotten"))
        ids.append(DesktopSessionID())
        desktops += [.init(displayID: .init(rawValue: "connected"), spaceID: .init(rawValue: 3)),
                     .init(displayID: .init(rawValue: "nowhere"), spaceID: .init(rawValue: 1))]

        #expect(store.storedDisplayIDs == [.init(rawValue: "connected"), .init(rawValue: "absent")])
        let owners = store.retainedSessionIDs
        for id in ids {
            #expect(owners.contains(id) == (store.retainedSession(id) != nil), "\(id)")
        }
        let native = store.retainedNativeDesktops
        for desktop in desktops {
            func owns(_ session: LayoutSession) -> Bool {
                session.displayID == desktop.displayID && session.nativeSpaceID == desktop.spaceID
            }
            let perEntry = store.allSessions(for: desktop.displayID).contains(where: owns)
                || store.retiredSessions.contains { owns($0.session) }
            #expect(native.contains(desktop) == perEntry, "\(desktop)")
        }
        // Every kind is present, so the comparison covers both answers.
        let kinds: [(String, Bool)] = [("connected", true), ("absent", true), ("unplugged", true),
            ("forgotten", false), ("evicted-1", false), ("evicted-33", true)]
        for (display, expected) in kinds {
            #expect(desktops.contains { $0.displayID.rawValue == display && native.contains($0) } == expected, "\(display)")
        }
        #expect(owners.count == store.retiredSessions.count + 4, "Four stored desktops plus the retired list")
    }
}

/// Membership checks ask the store directly instead of building the
/// active-session dictionary. The direct answer must match the dictionary
/// for active, inactive and retired desktops on several displays.
struct LayoutSessionActiveSearchTests {
    @Test func activeSearchMatchesTheSessionsDictionary() throws {
        var store = LayoutSessionStore()
        func add(_ display: String, space: UInt64, window: String, mode: LayoutMode) -> LayoutSession {
            let id = WindowID(rawValue: window)
            return store.activate(displayID: DisplayID(rawValue: display), windowIDs: [id], focusedWindowID: id,
                defaultMode: mode, reuseActiveWhenUnmatched: false,
                nativeSpaceID: NativeSpaceID(rawValue: space)).session
        }
        // The first desktop on "left" becomes inactive when its second desktop
        // becomes active. "right" keeps one active desktop. "unplugged" retires.
        let inactive = add("left", space: 1, window: "inactive", mode: .tabbed)
        let activeLeft = add("left", space: 2, window: "active-left", mode: .manual)
        let activeRight = add("right", space: 3, window: "active-right", mode: .bento)
        let retired = add("unplugged", space: 4, window: "retired", mode: .tabbed)
        store.removeMissingDisplays([.init(rawValue: "left"), .init(rawValue: "right")])

        // Every kind is present, so the comparison covers both answers.
        #expect(Set(store.sessions.values.map(\.id)) == [activeLeft.id, activeRight.id])
        #expect(store.allSessions(for: .init(rawValue: "left")).contains { $0.id == inactive.id })
        #expect(store.retiredSessions.contains { $0.session.id == retired.id })

        func expectSame(_ matches: (LayoutSession) -> Bool, _ expected: Bool, _ label: String) {
            #expect(store.sessions.values.contains(where: matches) == expected, "\(label) dictionary")
            #expect(store.containsActiveSession(where: matches) == expected, "\(label) direct")
        }
        expectSame({ _ in false }, false, "none")
        expectSame({ _ in true }, true, "any")
        expectSame({ $0.id == activeLeft.id }, true, "active left")
        expectSame({ $0.id == activeRight.id }, true, "active right")
        expectSame({ $0.id == inactive.id }, false, "inactive")
        expectSame({ $0.id == retired.id }, false, "retired")
        // Only the inactive and retired desktops use Tabbed.
        expectSame({ $0.mode == .tabbed }, false, "tabbed")
        expectSame({ $0.mode == .bento || $0.mode == .tabbed }, true, "bento or tabbed")
        expectSame({ $0.mode == .tabbed && $0.windowIDs.contains(.init(rawValue: "retired")) }, false, "retired member")
        expectSame({ $0.windowIDs.contains(.init(rawValue: "active-right")) }, true, "active member")

        // With no active session, nothing matches.
        let empty = LayoutSessionStore()
        #expect(!empty.containsActiveSession { _ in true })
        #expect(!empty.sessions.values.contains { _ in true })
    }
}
