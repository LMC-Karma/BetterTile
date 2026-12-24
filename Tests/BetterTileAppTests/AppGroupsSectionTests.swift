import AppKit
import BetterTileCore
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor @Suite(.appTestApplication, .serialized) struct AppGroupsSectionTests {
    private func app(_ name: String, _ id: String) -> ApplicationChoice {
        .init(bundleIdentifier: id, name: name, url: URL(filePath: "/fake/\(id).app"))
    }
    private func setup(_ apps: [ApplicationChoice]) async -> (URL, AppGroupsStore, InMemoryAppGroupsPreferences) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = InMemoryAppGroupsPreferences()
        let store = AppGroupsStore(directory: root, catalog: { apps }, preferences: defaults, defaultBrowserURL: { nil })
        await store.load()
        return (root, store, defaults)
    }
    @Test func suggestionsPersistAndOtherBecomesNormal() async throws {
        let apps = [app("Safari", "com.apple.Safari"), app("Xcode", "com.apple.dt.Xcode")]
        let (root, store, defaults) = await setup(apps); defer { try? FileManager.default.removeItem(at: root) }
        #expect(store.suggestedNames == ["Browser", "Coding"])
        try store.keepSuggestion("Browser")
        #expect(String(decoding: try Data(contentsOf: store.fileURL), as: UTF8.self).hasPrefix("// BetterTile App Groups"))
        #expect(store.suggestedNames.isEmpty)
        #expect(store.document.groups.map(\.name) == ["Browser", "Coding"])
        let second = AppGroupsStore(directory: root, catalog: { apps }, preferences: defaults, defaultBrowserURL: { nil })
        await second.load(); #expect(second.suggestedNames.isEmpty)
        try FileManager.default.removeItem(at: second.fileURL)
        await second.reload(); try second.removeSuggestion("Browser")
        let third = AppGroupsStore(directory: root, catalog: { apps }, preferences: defaults, defaultBrowserURL: { nil })
        await third.load(); #expect(third.document.groups.map(\.name) == ["Coding"]); #expect(third.suggestedNames.isEmpty)
        try FileManager.default.removeItem(at: third.fileURL)
        await third.reload(); #expect(third.document.groups.map(\.name) == ["Coding"])
    }
    @Test func reorderChooseAndRevision() async throws {
        let apps = [app("Google Chrome", "com.google.Chrome"), app("Chrome Canary", "com.google.Canary")]
        let (root, store, _) = await setup(apps); defer { try? FileManager.default.removeItem(at: root) }
        try store.save(.init(groups: [.init(name: "Web", apps: [.init(name: "Chrome"), .init(name: "Missing")])]))
        var changes = 0
        let model = AppGroupsSectionModel(store: store, didChange: { changes += 1 })
        model.choose(apps[1], at: 0)
        #expect(store.document.groups[0].apps[0] == .init(name: "Chrome", bundleID: apps[1].id))
        model.move(from: 0, to: 2)
        let saved = try AppGroupsDocument.decode(Data(contentsOf: store.fileURL))
        #expect(saved.groups[0].apps.map(\.name) == ["Missing", "Chrome"])
        await model.reload(); #expect(changes == 3)
    }
    @Test func renameOrdersEditorActionsAndSaveFailureStops() async throws {
        let (root, store, _) = await setup([]); defer { try? FileManager.default.removeItem(at: root) }
        try store.save(.init(groups: [.init(name: "Old", apps: [])]))
        var events: [String] = []; var fail = false; var changes = 0
        let bridge = AppGroupsEditorBridge(hasUnsavedChanges: { true }, save: {
            events.append("save"); if fail { throw SavedLayoutFileError(message: "Save failed") }
        }, discard: { events.append("discard") }, reload: { events.append("reload") })
        let model = AppGroupsSectionModel(store: store, editor: bridge, didChange: { changes += 1 })
        model.requestRename("New"); #expect(model.pendingRename == "New"); #expect(events.isEmpty)
        model.pendingRename = nil; #expect(store.document.groups[0].name == "Old")
        model.requestRename("New"); fail = true; model.resolvePendingRename(saveChanges: true)
        #expect(events == ["save"]); #expect(store.document.groups[0].name == "Old")
        events = []; fail = false; model.requestRename("New"); model.resolvePendingRename(saveChanges: true)
        #expect(events == ["save", "reload"]); #expect(store.document.groups[0].name == "New"); #expect(changes == 1)
        events = []; model.requestRename("Other"); model.resolvePendingRename(saveChanges: false)
        #expect(events == ["discard", "reload"]); #expect(store.document.groups[0].name == "Other"); #expect(changes == 2)
    }
}
