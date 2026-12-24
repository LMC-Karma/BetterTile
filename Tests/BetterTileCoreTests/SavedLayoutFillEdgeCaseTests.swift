import Foundation
import Testing
@testable import BetterTileCore

@Suite(.serialized) struct SavedLayoutFillEdgeCaseTests {
    let bounds = BTRect(x: 0, y: 0, width: 1200, height: 800)
    let app = "com.test.A"
    func window(_ id: String, app: String = "com.test.A", frame: BTRect? = nil,
                rank: Int = .max) -> SavedLayoutEligibleWindow {
        .init(id: .init(rawValue: id), bundleID: app,
              frame: frame ?? .init(x: 20, y: 20, width: 300, height: 400), frontRank: rank)
    }

    @Test(arguments: ["added", "floating", "tabs"])
    func settledExtraMembershipMakesRepeatApplyEmpty(kind: String) throws {
        let tabbed = kind == "tabs"
        let document = SavedLayoutDocument(name: "Repeat", mode: tabbed ? .tabbed : .bento,
            layout: tabbed ? .group("pane") : .slot("main"),
            slots: [.init(id: "main", prefer: [.app(app)])],
            groups: tabbed ? [.init(id: "pane", slots: ["main"], selected: "main")] : [],
            extraWindows: kind == "added" ? .addAsPanes : .float)
        let windows = [window("a", rank: 1), window("b", app: "com.test.B", rank: 0)]
        let first = try SavedLayoutPlanner.plan(document, in: bounds, windows: windows)
        let settled = windows.map { original in
            var window = original
            if let frame = first.placements.first(where: { $0.windowID == window.id })?.frame { window.frame = frame }
            return window
        }
        let repeated = try SavedLayoutPlanner.plan(document, in: bounds, windows: settled,
                                                   currentSession: first.targetSession)
        #expect(repeated.placements.isEmpty)
        #expect(repeated.targetSession == first.targetSession)
        #expect(repeated.needsSessionUpdate == false)
        #expect(repeated.isEmpty)
        if kind == "added" { #expect(repeated.extras[.init(rawValue: "b")] == .addedAsPane) }
        if kind == "floating" { #expect(repeated.extras[.init(rawValue: "b")] == .floating) }
    }

}
