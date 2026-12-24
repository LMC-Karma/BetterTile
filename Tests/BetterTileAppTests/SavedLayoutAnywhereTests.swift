import AppKit
import SwiftUI
import Testing
import BetterTileCore
@testable import BetterTileMacOS
@testable import BetterTileApp

@MainActor private final class ActionWheelPresenter: LayoutWheelPresenting {
    var presentations: [LayoutWheelPresentation] = []
    func open(_ value: LayoutWheelPresentation) { presentations.append(value) }
    func update(_ value: LayoutWheelPresentation) { presentations.append(value) }
    func showPlacements(_ placements: [Placement]) {}
    func hidePlacements() {}
    func close() {}
}

@Suite(.appTestApplication) @MainActor struct SavedLayoutAnywhereTests {
    @Test func aCancelledWheelAndOwnActivationNeverGrantFallbackProvenance() throws {
        let f = try SavedLayoutActionFixture(); defer { f.close() }
        let presenter = ActionWheelPresenter()
        let controller = controller(f, presenter)
        defer { controller.stop() }
        activate(controller)
        controller.handleKey(.escape)
        f.system.focusedWindowIsAbsent = true
        f.model.handleApplicationActivation(fromManagedApplication: false)
        #expect(!f.model.applySavedLayoutAction(f.url.lastPathComponent))
        #expect(f.model.statusMessage == "Focus an app window to apply a layout.")
        #expect(f.system.frameWriteCounts.isEmpty)
    }
    @Test func realWheelCallbacksCategoryAndMoreOpenNoApplyAndLayoutReleaseUsesFocus() async throws {
        let f = try SavedLayoutActionFixture(); defer { f.close() }
        for n in 1...9 {
            var document = f.document; document.name = "Layout \(n)"
            let url = try f.files.create(SavedLayoutValidator.encode(document))
            f.model.savedLayoutActions.refresh()
            #expect(f.model.setSavedLayoutActions(url.lastPathComponent, .init(showInWheel: true)))
        }
        let presenter = ActionWheelPresenter()
        let wheel = controller(f, presenter); defer { wheel.stop() }
        wheel.savedLayouts = f.model.savedLayoutActions.wheelEntries.map { .init(file: $0.file, name: $0.name) }
        var chooser: [SavedLayoutActionEntry] = []
        f.model.showSavedLayoutChooser = { chooser = $0 }
        let applier = try #require(f.model.savedLayoutApplier)
        let snapshot = applier.snapshot; var inventories = 0
        applier.snapshot = { inventories += 1; return try snapshot() }
        activate(wheel); aimCategory(wheel)
        wheel.handleModifiers([])
        #expect(applier.lastDocument == nil && inventories == 0 && chooser.isEmpty)
        activate(wheel, generation: 2); aimCategory(wheel); wheel.handleKey(.outerRing)
        for _ in 0..<6 { wheel.handleKey(.nextSector) }
        wheel.handleModifiers([])
        #expect(chooser.count == 4)
        #expect(applier.lastDocument == nil && inventories == 0)
        activate(wheel, generation: 3); aimCategory(wheel); wheel.handleKey(.outerRing)
        for _ in 0..<6 { wheel.handleKey(.nextSector) }
        #expect(inventories == 0) // Every Saved slice was aimed through the real preview callback.
        wheel.handleKey(.previousSector) // Fifth actual layout, not More.
        wheel.handleModifiers([])
        await f.finish()
        #expect(inventories > 0 && applier.lastRun?.result.placed == 1)
        #expect(applier.lastDesktop?.displayID == f.other.id)
        #expect(f.model.savedLayoutActionTargetName == "Studio")
    }

    private func controller(_ f: SavedLayoutActionFixture, _ presenter: ActionWheelPresenter) -> LayoutWheelController {
        let controller = LayoutWheelController(configuration: .init(layoutWheel: .init(style: .grouped)), presenter: presenter,
            pointerProvider: { .init(x: 1500, y: 400) }, addGlobalMonitor: { _, _ in NSObject() },
            addLocalMonitor: { _, _ in NSObject() }, removeMonitor: { _ in })
        // Identical model callbacks to production, not fixed-display stubs.
        controller.captureHandler = { f.model.captureLayoutWheelTarget(pointer: $0) }
        controller.previewHandler = { f.model.previewLayoutWheel($0, for: $1) }
        controller.commitHandler = { f.model.performLayoutWheel($0, for: $1) }
        controller.savedLayoutNavigationHandler = { f.model.navigateSavedLayoutWheel($0, target: $1) }
        controller.start()
        return controller
    }
    private func activate(_ controller: LayoutWheelController, generation: Int = 1) {
        controller.handleModifiers([.control, .option, .shift])
        controller.handleActivationDeadline(generation: generation)
    }
    private func aimCategory(_ wheel: LayoutWheelController) {
        for _ in 0..<6 { wheel.handleKey(.nextSector) }
        wheel.handleKey(.outerRing)
        for _ in 0..<6 { wheel.handleKey(.nextSector) }
    }
}

/// Export only in this dedicated snapshot suite; normal validation never writes captures.
@Suite(.appTestApplication, .settingsUI, .serialized) @MainActor struct SavedLayoutAnywhereSnapshotTests {

    private func capture(_ content: some View, dark: Bool, width: Double, height: Double = 1300, name: String, folder: String) throws {
        let host = try SettingsSnapshotHost(content, dark: dark, width: width, height: height)
        defer { host.close() }
        #expect(!host.window.isVisible)
        let bitmap = try host.render()
        try #require(bitmap.representation(using: .png, properties: [:])).write(to:
            URL(filePath: folder).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
    }
}
