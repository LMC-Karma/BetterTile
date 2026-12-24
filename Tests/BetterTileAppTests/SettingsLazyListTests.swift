import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .settingsUI, .serialized)
struct SettingsLazyListTests {
    @Test func menuCollectionPreservesScrolledSelectionAcrossAddRemoveAndShortcutEdits() async throws {
        let all = WindowActionGroup.flattenedActions
        #expect(all.count >= 40)
        var saved = Array(all.dropLast())
        let host = NSHostingView(rootView: AnyView(MenuActionCollection(actions: saved, shortcuts: [],
            commit: { order, _ in saved = order }).frame(width: 328, height: 200)))
        host.frame = NSRect(x: 0, y: 0, width: 328, height: 200)
        let window = OffscreenTestWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.close(); window.contentView = nil }
        try await settle(host)
        let collection = try #require(find(MenuReorderCollectionView.self, in: host))
        let coordinator = try #require(collection.delegate as? MenuActionCollection.Coordinator)
        let index = 20
        let action = saved[index]
        collection.selectionIndexPaths = [IndexPath(item: index, section: 0)]
        collection.scrollToItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .centeredVertically)
        try await settle(host)
        let scroll = try #require(collection.enclosingScrollView)
        let origin = scroll.contentView.bounds.origin
        func update(_ actions: [WindowAction], shortcuts: [ShortcutBinding] = []) async throws {
            saved = actions
            host.rootView = AnyView(MenuActionCollection(actions: actions, shortcuts: shortcuts,
                commit: { order, _ in saved = order }).frame(width: 328, height: 200))
            try await settle(host)
        }
        try await update(all)
        #expect(scroll.contentView.bounds.origin == origin)
        #expect(coordinator.displayed[try #require(collection.selectionIndexPaths.first).item] == action)
        try await update(Array(all.dropFirst()))
        #expect(scroll.contentView.bounds.origin == origin)
        #expect(coordinator.displayed[try #require(collection.selectionIndexPaths.first).item] == action)
        // Updating item content must use the same native collection and keep its scroll/selection.
        try await update(saved, shortcuts: BetterTileConfiguration().shortcuts)
        #expect(find(MenuReorderCollectionView.self, in: host) === collection)
        #expect(scroll.contentView.bounds.origin == origin)
        #expect(coordinator.displayed[try #require(collection.selectionIndexPaths.first).item] == action)
        coordinator.move(action, by: 1, in: collection)
        #expect(saved == coordinator.displayed)
        #expect(coordinator.displayed[try #require(collection.selectionIndexPaths.first).item] == action)
        coordinator.beginDrag(at: 0, in: collection)
        let last = try #require(collection.layoutAttributesForItem(at: IndexPath(item: saved.count - 1, section: 0))).frame
        coordinator.previewDrop(at: CGPoint(x: last.midX, y: last.midY), in: collection, finishing: true)
        coordinator.endDrag(in: collection) // Cancel uses the already existing drag path.
        #expect(coordinator.displayed == saved)
    }

    /// The catalogue lists every group in its own order, whatever order the menu has, and a search
    /// filters the lower groups too, not only the groups a lazy stack has built.
    @Test func menuCatalogueKeepsGroupOrderAndSearchesEveryGroup() throws {
        let all = MenuActionCatalogue.groups(search: "")
        #expect(all.map(\.group) == WindowActionGroup.allCases)
        #expect(all.flatMap(\.actions) == WindowActionGroup.flattenedActions)

        let lastGroup = try #require(WindowActionGroup.allCases.last)
        let lastAction = try #require(lastGroup.actions.last)
        let found = MenuActionCatalogue.groups(search: "  \(lastAction.title)  ")
        #expect(found.contains { $0.group == lastGroup && $0.actions.contains(lastAction) })
        for query in [lastAction.title, "display", "third"] {
            let shown = MenuActionCatalogue.groups(search: query)
            let expected = WindowActionGroup.allCases.flatMap { group in
                group.actions.filter { $0.title.localizedStandardContains(query) || group.title.localizedStandardContains(query) }
            }
            #expect(shown.flatMap(\.actions) == expected, "query \(query)")
            #expect(shown.allSatisfy { !$0.actions.isEmpty })
        }
        let byGroup = MenuActionCatalogue.groups(search: lastGroup.title)
        #expect(byGroup.first { $0.group == lastGroup }?.actions == lastGroup.actions)
        #expect(MenuActionCatalogue.groups(search: "unmatched-action-query").isEmpty)
    }

    /// A checkbox adds its action at the end of the menu and removes it in place. Reordering the menu
    /// changes neither the catalogue order nor which actions are checked.
    @Test func menuCatalogueSelectionKeepsTheMenuOrder() throws {
        let reordered = Array(WindowAction.menuBarDefaultOrder.reversed())
        let lower = try #require(WindowActionGroup.allCases.last?.actions.first { !reordered.contains($0) })
        let added = try #require(MenuActionCatalogue.setting(lower, visible: true, in: reordered))
        #expect(added == reordered + [lower])
        #expect(MenuActionCatalogue.setting(lower, visible: true, in: added) == nil)
        let middle = reordered[reordered.count / 2]
        let removed = try #require(MenuActionCatalogue.setting(middle, visible: false, in: added))
        #expect(removed == added.filter { $0 != middle })
        #expect(MenuActionCatalogue.groups(search: "").flatMap(\.actions) == WindowActionGroup.flattenedActions)
    }

    /// A drag in Your menu starts in the native collection view. Nothing the page draws around the menu replica,
    /// such as its rim, shadow or glass, may take the pointer from a tile.
    @Test func menuPageTilesReceiveThePointerInTheCollectionView() async throws {
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let host = NSHostingView(rootView: MenuBarSettings(model: model).frame(width: 800, height: 1400))
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 1400)
        let window = OffscreenTestWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.close(); window.contentView = nil }
        try await settle(host)
        let collection = try #require(find(MenuReorderCollectionView.self, in: host))
        try await waitForSettingsUI("the menu tiles", in: host) { collection.numberOfItems(inSection: 0) > 3 }
        for index in 0..<4 {
            let frame = try #require(collection.layoutAttributesForItem(at: IndexPath(item: index, section: 0))).frame
            let point = collection.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil)
            let hit = try #require(window.contentView?.superview?.hitTest(point) ?? window.contentView?.hitTest(point))
            #expect(hit.isDescendant(of: collection), "Tile \(index) hit \(type(of: hit)), not the collection view")
            // A tile's label hands mouse events on to the collection view, which starts the drag.
            var responder: NSResponder? = hit
            while let current = responder, current !== collection { responder = current.nextResponder }
            #expect(responder === collection)
        }
    }

    private func settle(_ view: NSView) async throws {
        var previous: NSRect?
        try await waitForSettingsUI("stable native list geometry", in: view) {
            let stable = previous == view.bounds && view.window != nil
            previous = view.bounds
            return stable
        }
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let result = view as? T { return result }
        for child in view.subviews { if let result = find(type, in: child) { return result } }
        return nil
    }
}
