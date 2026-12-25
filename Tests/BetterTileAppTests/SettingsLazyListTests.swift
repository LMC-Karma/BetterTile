import AppKit
import BetterTileCore
import BetterTileMacOS
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .settingsUI, .serialized)
struct SettingsLazyListTests {
    @Test func menuCollectionPreservesScrolledSelectionAcrossAddRemoveAndShortcutEdits() async throws {
        let all = WindowActionGroup.flattenedActions.map(AppCommand.window)
        #expect(all.count >= 40)
        var saved = Array(all.dropLast())
        let host = NSHostingView(rootView: AnyView(MenuActionCollection(actions: saved,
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
        func update(_ actions: [AppCommand], shortcuts: [ShortcutBinding] = []) async throws {
            saved = actions
            host.rootView = AnyView(MenuActionCollection(actions: actions,
                shortcut: { command in shortcuts.first { .window($0.action) == command }?.shortcut },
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
        let model = makeModel(system: FakeAppWindowSystem())
        defer { model.shutdown() }
        let all = model.commandSections(on: .panel)
        #expect(all.map(\.section) == CommandSection.allCases)
        #expect(Array(all.flatMap(\.commands).prefix(41)) == WindowActionGroup.flattenedActions.map(AppCommand.window))
        #expect(Set(all.flatMap(\.commands)).isSuperset(of: AppCommand.catalog.filter { $0.exclusion(on: .panel) == nil }))
        #expect(Set(all.flatMap(\.commands)).count == all.flatMap(\.commands).count, "A command is listed once")

        for query in ["display", "third", "Restore Setup"] {
            let shown = model.commandSections(on: .panel, matching: "  \(query)  ").flatMap(\.commands)
            let titled = all.flatMap { section, commands in
                commands.filter { $0.title.localizedStandardContains(query) || section.title.localizedStandardContains(query) }
            }
            #expect(!titled.isEmpty && Set(shown).isSuperset(of: titled), "query \(query)")
        }
        // Other words find a command, but never every window action.
        #expect(model.commandSections(on: .panel, matching: "alt tab").flatMap(\.commands) == [.action(.windowSwitcher)])
        #expect(!model.commandSections(on: .panel, matching: "snap").flatMap(\.commands).contains(.window(.leftHalf)))
        #expect(model.commandSections(on: .panel, matching: CommandSection.setup.title).first { $0.section == .setup }?.commands
            == [.action(.saveSetup), .action(.restoreSetup)])
        #expect(model.commandSections(on: .panel, matching: "unmatched-action-query").isEmpty)
    }

    /// A checkbox adds its action at the end of the menu and removes it in place. Reordering the menu
    /// changes neither the catalogue order nor which actions are checked.
    @Test func menuCatalogueSelectionKeepsTheMenuOrder() throws {
        let reordered = Array(WindowAction.menuBarDefaultOrder.reversed()).map(AppCommand.window)
        let lower = AppCommand.action(.restoreSetup)
        let added = try #require(MenuActionCatalogue.setting(lower, visible: true, in: reordered))
        #expect(added == reordered + [lower])
        #expect(MenuActionCatalogue.setting(lower, visible: true, in: added) == nil)
        let middle = reordered[reordered.count / 2]
        let removed = try #require(MenuActionCatalogue.setting(middle, visible: false, in: added))
        #expect(removed == added.filter { $0 != middle })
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
