import BetterTileCore
import Testing
@testable import BetterTileApp

@Test(.appTestApplication, arguments: [LayoutMode.bento, .tabbed]) @MainActor
func savedLayoutApplyStopsItsBatchWhenNativeOwnershipChanges(mode: LayoutMode) async throws {
    let h = ApplyHarness()
    defer { h.close() }
    h.addWindow()
    h.addWindow("com.apple.Safari", id: "safari", pid: 43)
    let model = h.model()
    defer { model.shutdown() }
    let applier = try #require(model.savedLayoutApplier)
    applier.observesKeyboard = false
    let document = SavedLayoutDocument(name: "Two panes", mode: mode,
        layout: .split(axis: .vertical, ratios: [0.5, 0.5], children:
            mode == .tabbed ? [.group("left"), .group("right")] : [.slot("one"), .slot("two")]),
        slots: [.init(id: "one", bundleID: "com.example.Editor"), .init(id: "two", bundleID: "com.apple.Safari")],
        groups: mode == .tabbed ? [.init(id: "left", slots: ["one"], selected: "one"),
            .init(id: "right", slots: ["two"], selected: "two")] : [])
    h.system.onFrameWrite = { _, _ in h.arrive(2) }
    let result = await applier.apply(document)
    #expect(result.placed == 0)
    #expect(h.system.frameWriteCounts.values.reduce(0, +) == 1)
    #expect(h.system.raiseRequests.isEmpty)
    #expect(model.statusMessage?.hasSuffix("You went to another desktop, so the layout stopped. Some windows stayed where the layout put them. Undo puts them back.") == true)
}
