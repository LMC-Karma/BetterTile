import AppKit
import Darwin
@testable import BetterTileMacOS
import BetterTileCore
import BetterTileTestSupport
import SwiftUI
import Testing
@testable import BetterTileApp

@MainActor private final class SavedLayoutWatchSpy: SavedLayoutWatching {
    var starts = 0
    var stops = 0
    var failStart = false
    var changed: (@MainActor () -> Void)?
    func start(directory: URL, actionsURL: URL, changed: @escaping @MainActor () -> Void) throws {
        starts += 1
        if failStart { throw CocoaError(.fileReadNoPermission) }
        self.changed = changed
    }
    func synchronize() throws {}
    func stop() { stops += 1; changed = nil }
}

@MainActor private final class SavedLayoutEventSpy: SavedLayoutFileEvents {
    var failure: POSIXErrorCode?
    var starts = 0
    var root: URL?
    var changed: (@MainActor ([URL], Bool) -> Void)?
    func start(root: URL, changed: @escaping @MainActor ([URL], Bool) -> Void) throws {
        starts += 1
        if let failure { throw POSIXError(failure) }
        self.root = root; self.changed = changed
    }
    func stop() { root = nil; changed = nil }
}

@Suite(.appTestApplication, .timeLimit(.minutes(1))) @MainActor struct SavedLayoutObservationTests {
    @Test func catalogUsesOnlyInjectedChangesAndStopsItsWatcher() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = SavedLayoutFiles(directory: root.appendingPathComponent("Saved Layouts"))
        let url = try files.create(SavedLayoutValidator.encode(.init(name: "Before", mode: .manual)))
        let watcher = SavedLayoutWatchSpy()
        let actions = SavedLayoutActions(files: files, watcher: watcher)
        defer { actions.stop() }
        var reloads = 0
        actions.didChange = { reloads += 1 }
        actions.start(); actions.start()
        #expect(watcher.starts == 1)
        #expect(actions.reloadTask == nil && reloads == 0)
        try SavedLayoutValidator.encode(.init(name: "After change", mode: .manual)).write(to: url, options: .atomic)
        watcher.changed?(); watcher.changed?()
        await actions.reloadTask?.value
        #expect(actions.entries.first?.name == "After change")
        #expect(reloads == 1 && actions.reloadTask == nil)
        watcher.changed?() // Duplicate OS notifications must not decode an unchanged catalog.
        await actions.reloadTask?.value
        #expect(reloads == 1 && actions.reloadTask == nil)
        let lateChange = watcher.changed
        actions.stop()
        #expect(watcher.changed == nil && watcher.stops == 1)
        lateChange?()
        #expect(actions.reloadTask == nil)
    }

    @Test func movedAndResizedEventsDoNotInvalidateSavedLayoutInventory() {
        let system = FakeAppWindowSystem()
        let model = makeOffscreenModel(system: system, startRuntime: false)
        defer { model.shutdown() }
        let revision = model.savedLayoutInventoryRevision
        for _ in 0..<50 {
            for kind in [WindowSystemEvent.Kind.moved, .resized] {
                system.eventHandler?(.init(kind: kind, windowID: system.windows.first?.id, processIdentifier: 42))
            }
        }
        #expect(model.savedLayoutInventoryRevision == revision)
    }

    @Test(arguments: [WindowSystemEvent.Kind.created, .destroyed, .minimized, .restored, .focused])
    func eligibleInventoryEventsStillInvalidateThePreview(kind: WindowSystemEvent.Kind) {
        let system = FakeAppWindowSystem()
        let model = makeOffscreenModel(system: system, startRuntime: false)
        defer { model.shutdown() }
        let revision = model.savedLayoutInventoryRevision
        system.eventHandler?(.init(kind: kind, windowID: system.windows.first?.id, processIdentifier: 42))
        #expect(model.savedLayoutInventoryRevision == revision + 1)
    }

    @Test func desktopChangesInvalidateThePreviewAfterStabilization() async throws {
        let system = FakeAppWindowSystem()
        let model = makeOffscreenModel(system: system, startRuntime: false)
        defer { model.shutdown() }
        let revision = model.savedLayoutInventoryRevision
        model.beginActiveSpaceStabilization()
        try await waitForSavedLayoutState("The desktop did not finish stabilizing.") { !model.isStabilizingSpace }
        #expect(model.savedLayoutInventoryRevision > revision)
    }
}

extension SavedLayoutObservationTests {
    @Test func folderRecreationKeepsSettingsUntilTheLibraryCanBeListedAgain() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = SavedLayoutFiles(directory: root.appendingPathComponent("Saved Layouts"))
        let document = SavedLayoutDocument(name: "Desk", mode: .manual)
        let data = try SavedLayoutValidator.encode(document)
        let url = try files.create(data)
        let watcher = SavedLayoutWatchSpy()
        let actions = SavedLayoutActions(files: files, watcher: watcher)
        defer { actions.stop() }
        #expect(actions.store.set(url.lastPathComponent, .init(showInMenuBar: true)))
        actions.start()
        try FileManager.default.removeItem(at: files.directory)
        watcher.changed?(); await actions.reloadTask?.value
        #expect(actions.entries.isEmpty)
        #expect(actions.store.settings(for: url.lastPathComponent).showInMenuBar)
        try FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        watcher.changed?(); await actions.reloadTask?.value
        #expect(actions.menuEntries.first?.file == url.lastPathComponent)
        // A confirmed file deletion in a present, readable library still removes its settings.
        var reloads = 0
        actions.didChange = { reloads += 1 }
        try FileManager.default.removeItem(at: url)
        watcher.changed?(); await actions.reloadTask?.value
        #expect(actions.store.settings(for: url.lastPathComponent) == .init())
        #expect(reloads == 1)
    }

}

@MainActor private func waitForCatalog(_ events: AsyncStream<Void>, until ready: () -> Bool) async throws {
    if ready() { return }
    for await _ in events { if ready() { return } }
    try #require(ready(), "The file-system change did not reach the Saved Layout catalog.")
}

extension SavedLayoutObservationTests {
    @Test func nativeWatcherFindsCreationInPlaceEditsReplacementAndRecreatedFolders() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = SavedLayoutFiles(directory: root.appendingPathComponent("Saved Layouts"))
        let actions = SavedLayoutActions(files: files)
        defer { actions.stop() }
        let (events, changed) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        defer { changed.finish() }
        actions.didChange = { changed.yield() }
        actions.start()
        let url = try files.create(SavedLayoutValidator.encode(.init(name: "Original", mode: .manual)))
        try await waitForCatalog(events) { actions.entries.first?.name == "Original" }
        let fixedDate = Date(timeIntervalSince1970: 1000)
        var dateObserved = false
        actions.didChange = { dateObserved = true; changed.yield() }
        try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: url.path)
        try await waitForCatalog(events) { dateObserved }
        let before = try #require(SavedLayoutFileStamp(url))
        let bytes = try SavedLayoutValidator.encode(SavedLayoutDocument(name: "In place", mode: .manual))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0); try handle.write(contentsOf: bytes); try handle.close()
        try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: url.path)
        let after = try #require(SavedLayoutFileStamp(url))
        #expect(before.identity == after.identity && before.size == after.size)
        #expect(before.modifiedSeconds == after.modifiedSeconds && before.modifiedNanoseconds == after.modifiedNanoseconds)
        try await waitForCatalog(events) { actions.entries.first?.name == "In place" }
        try SavedLayoutValidator.encode(.init(name: "Replaced", mode: .manual)).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: url.path)
        try await waitForCatalog(events) { actions.entries.first?.name == "Replaced" }
        try FileManager.default.removeItem(at: files.directory)
        try await waitForCatalog(events) { actions.entries.isEmpty }
        _ = try files.create(SavedLayoutValidator.encode(.init(name: "Folder recreated", mode: .manual)))
        try await waitForCatalog(events) { actions.entries.first?.name == "Folder recreated" }
        try FileManager.default.removeItem(at: root)
        try await waitForCatalog(events) { actions.entries.isEmpty }
        _ = try files.create(SavedLayoutValidator.encode(.init(name: "Parent recreated", mode: .manual)))
        try await waitForCatalog(events) { actions.entries.first?.name == "Parent recreated" }
        try FileManager.default.removeItem(at: files.directory)
        _ = try files.create(SavedLayoutValidator.encode(.init(name: "Recreated without a gap", mode: .manual)))
        try await waitForCatalog(events) { actions.entries.first?.name == "Recreated without a gap" }
    }

    @Test func nativeWatcherReloadsAnExternallyReplacedActionsFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = SavedLayoutFiles(directory: root.appendingPathComponent("Saved Layouts"))
        let url = try files.create(SavedLayoutValidator.encode(.init(name: "Desk", mode: .manual)))
        let actions = SavedLayoutActions(files: files)
        defer { actions.stop() }
        let (events, changed) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        defer { changed.finish() }
        actions.didChange = { changed.yield() }
        actions.start()
        let external = SavedLayoutActionStore(files: files)
        #expect(external.set(url.lastPathComponent, .init(showInWheel: true)))
        try await waitForCatalog(events) { actions.wheelEntries.first?.file == url.lastPathComponent }
        #expect(external.set(url.lastPathComponent, .init(showInMenuBar: true)))
        try await waitForCatalog(events) { actions.menuEntries.first?.file == url.lastPathComponent && actions.wheelEntries.isEmpty }
        try FileManager.default.removeItem(at: actions.store.url)
        try await waitForCatalog(events) { actions.menuEntries.isEmpty }
    }

}

extension SavedLayoutObservationTests {
    @Test func partialWritesWaitForTheTrailingEdgeAndRetryWithoutPublishingAnEmptyCatalog() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = SavedLayoutFiles(directory: root.appendingPathComponent("Saved Layouts"))
        let url = try files.create(SavedLayoutValidator.encode(.init(name: "Before", mode: .manual)))
        let watcher = SavedLayoutWatchSpy(), clock = ManualClock()
        let actions = SavedLayoutActions(files: files, watcher: watcher, clock: clock.clock)
        defer { actions.stop() }
        var reloads = 0
        actions.didChange = { reloads += 1 }
        actions.start()
        let data = try SavedLayoutValidator.encode(SavedLayoutDocument(name: "After", mode: .manual))
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0); try handle.write(contentsOf: data.prefix(data.count / 2))
        watcher.changed?()
        var finished = false
        let first = try #require(actions.reloadTask)
        let completion = Task { await first.value; finished = true }
        defer { completion.cancel() }
        try await waitForSavedLayoutState("The reload neither waited nor completed.") { clock.pendingSleepCount == 1 || finished }
        try #require(clock.pendingSleepCount == 1)
        clock.advance(by: .milliseconds(100))
        watcher.changed?() // A second write notification resets the trailing delay.
        await clock.waitForSleepers(count: 1)
        let trailing = try #require(actions.reloadTask)
        clock.advance(by: .milliseconds(149))
        #expect(reloads == 0 && actions.entries.first?.name == "Before")
        clock.advance(by: .milliseconds(1))
        await clock.waitForSleepers(count: 1) // Invalid data gets a bounded retry, not a publication.
        #expect(reloads == 0 && actions.entries.first?.name == "Before")
        try handle.write(contentsOf: data.suffix(data.count - data.count / 2)); try handle.close()
        // No additional notification: the retry itself must find the completed file.
        clock.advance(by: .milliseconds(50))
        await trailing.value
        #expect(actions.entries.first?.name == "After" && reloads == 1)
        #expect(actions.reloadTask == nil && clock.pendingSleepCount == 0)
    }

    @Test func libraryReloadRestartsAFailedWatch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let watcher = SavedLayoutWatchSpy(); watcher.failStart = true
        let actions = SavedLayoutActions(files: .init(directory: root.appendingPathComponent("Saved Layouts")), watcher: watcher)
        defer { actions.stop() }
        actions.start()
        #expect(watcher.starts == 1 && actions.message != nil)
        watcher.failStart = false
        actions.reload()
        #expect(watcher.starts == 2 && watcher.changed != nil && actions.message == nil)
    }
}

extension SavedLayoutObservationTests {

}

extension SavedLayoutObservationTests {
    @Test func aPermanentlyInvalidWritePublishesOnceAtTheRetryLimitAndStopsWaiting() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = SavedLayoutFiles(directory: root.appendingPathComponent("Saved Layouts"))
        let url = try files.create(SavedLayoutValidator.encode(.init(name: "Before", mode: .manual)))
        let watcher = SavedLayoutWatchSpy(), clock = ManualClock()
        let actions = SavedLayoutActions(files: files, watcher: watcher, clock: clock.clock)
        defer { actions.stop() }
        #expect(actions.store.set(url.lastPathComponent, .init(showInMenuBar: true)))
        var reloads = 0
        actions.didChange = { reloads += 1 }
        actions.start()
        try Data("{".utf8).write(to: url)
        watcher.changed?()
        await clock.waitForSleepers(count: 1)
        let queued = try #require(actions.reloadTask)
        clock.advance(by: .milliseconds(150))
        await clock.waitForSleepers(count: 1)
        #expect(actions.entries.first?.name == "Before" && reloads == 0)
        clock.advance(by: .milliseconds(350))
        await queued.value
        #expect(actions.entries.isEmpty && reloads == 1)
        #expect(actions.store.settings(for: url.lastPathComponent).showInMenuBar)
        #expect(actions.reloadTask == nil && clock.pendingSleepCount == 0)
    }
}

extension SavedLayoutObservationTests {
}

extension SavedLayoutObservationTests {
}

extension SavedLayoutObservationTests {
    @Test func fileEventsIgnoreSiblingsRecoverDroppedEventsAndStopOnRelease() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = SavedLayoutFiles(directory: root.appendingPathComponent("Saved Layouts"))
        let url = try files.create(SavedLayoutValidator.encode(.init(name: "Desk", mode: .manual)))
        let backend = SavedLayoutEventSpy()
        var watcher: SavedLayoutFileWatcher? = .init(events: backend)
        var changes = 0
        try watcher?.start(directory: files.directory, actionsURL: root.appendingPathComponent("Layout Actions.json"), changed: { changes += 1 })
        changes = 0
        backend.changed?([root.appendingPathComponent("configuration.json")], false)
        #expect(changes == 0)
        backend.changed?([url], false)
        #expect(changes == 1)
        backend.changed?([], true)
        #expect(changes == 2)
        try watcher?.synchronize()
        #expect(backend.starts == 2 && backend.root != nil)
        let late = backend.changed
        watcher = nil
        #expect(backend.root == nil && backend.changed == nil)
        let before = changes
        late?([url], true)
        #expect(changes == before)
    }
}

extension SavedLayoutObservationTests {
    @Test func releasingACatalogCancelsItsPendingWaitAndStopsObservation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let watcher = SavedLayoutWatchSpy(), clock = ManualClock()
        var actions: SavedLayoutActions? = .init(files: .init(directory: root.appendingPathComponent("Saved Layouts")),
            watcher: watcher, clock: clock.clock)
        actions?.start(); watcher.changed?()
        await clock.waitForSleepers(count: 1)
        let queued = try #require(actions?.reloadTask)
        defer { queued.cancel() }
        actions = nil
        try #require(clock.pendingSleepCount == 0)
        await queued.value
        #expect(watcher.changed == nil)
    }
}
