// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 LMC-Karma

import BetterTileCore
import Foundation
import Testing
@testable import BetterTileApp

@MainActor struct WorkspaceStoreTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var url: URL { directory.appendingPathComponent("Workspaces.json") }
    private let window = WindowID(rawValue: "private-runtime-window-id")
    private let record = WorkspaceStore.Record(id: UUID(), name: "Writing", defaultLayoutFile: nil,
                                               remindAtSignIn: false, checkpoint: nil)

    private func capture(_ session: SavedLayoutSession = .manual) throws -> SavedLayoutDocument {
        try SavedLayoutCapture.capture(name: "Workspace", input: .init(session: session,
            bundleIDs: [window: "com.example.Editor"], frames: [window: BTRect(x: 30, y: 17, width: 430, height: 500)],
            workArea: BTRect(x: 0, y: 0, width: 1290, height: 801)))
    }

    @Test func versionOneLoginFlagRemainsOnlyAReminder() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy: [String: Any] = ["id": record.id.uuidString, "name": record.name, "prepareAtLogin": true]
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "records": [legacy]])
        try data.write(to: url)
        let store = WorkspaceStore(url: url)
        var expected = record
        expected.remindAtSignIn = true
        #expect(store.load() == [expected])
        expected.name = "Writing again"
        try #require(store.save([expected]))
        #expect(WorkspaceStore(url: url).load() == [expected])
        let stored = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let records = try #require(stored["records"] as? [[String: Any]])
        #expect(records.first?["prepareAtLogin"] as? Bool == true)
        #expect(records.first?["reservation"] == nil)
    }

    @Test func everyReplacementIsReadableOnlyByTheOwner() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(url: url)
        for records in [[record], []] {
            try #require(store.save(records))
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
        }
    }

    @Test func loadingDoesNotCreateFilesAndCapturesRoundTripWithoutRuntimeIDs() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(url: url)
        #expect(store.load().isEmpty)
        #expect(store.problem == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))

        var tabs = TabbedLayoutState(preset: .columns)
        tabs.reconcile(windowIDs: [window], removed: [], focused: window)
        let sessions: [SavedLayoutSession] = [.manual, .bento(.init(root: .leaf(window))), .tabbed(tabs)]
        let records = try [record] + sessions.map { session in
            WorkspaceStore.Record(id: UUID(), name: session.mode.rawValue, defaultLayoutFile: "Notes.json",
                                  remindAtSignIn: true, checkpoint: try capture(session))
        }
        try #require(store.save(records))
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("com.example.Editor"))
        #expect(!text.contains(window.rawValue))
        #expect(!text.contains(tabs.activePaneID.uuidString))
        let reopened = WorkspaceStore(url: url)
        #expect(reopened.load() == records)
        #expect(reopened.save([record]))
        #expect(reopened.save([]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["Workspaces.json"])
        #expect(!String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("com.example.Editor"))
    }

    @Test func invalidRecordsLeaveTheLastSaveIntact() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(url: url)
        try #require(store.save([record]))
        let baseline = try Data(contentsOf: url)
        #expect(!store.save([record, record]))
        let tooMany = (1...129).map {
            WorkspaceStore.Record(id: UUID(), name: "Workspace \($0)", defaultLayoutFile: nil,
                                  remindAtSignIn: false, checkpoint: nil)
        }
        #expect(!store.save(tooMany))
        for name in [" ", "Two\nlines", String(repeating: "a", count: 257)] {
            var invalid = record
            invalid.name = name
            #expect(!store.save([invalid]))
        }
        for file in ["../other.json", "/Applications/Example.app", "https://example.org/a.json", ".hidden.json"] {
            var invalid = record
            invalid.defaultLayoutFile = file
            #expect(!store.save([invalid]))
        }
        #expect(try Data(contentsOf: url) == baseline)
        #expect(store.problem != nil)
        #expect(store.save([record]))
        #expect(store.problem == nil)
    }

    @Test func editedLayoutFieldsAreRejectedBothOnSaveAndLoad() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let edits: [(inout SavedLayoutDocument) -> Void] = [
            { $0.version += 1 },
            { $0.name = "Private title" },
            { $0.keepForNewWindows = true },
            { $0.slots[0].prefer = [.group("Private name")] },
            { $0.slots[0].prefer = [.app("/Applications/Example.app")] },
            { $0.slots[0].prefer.append(.app("com.example.Other")) },
            { $0.slots[0].id = "native-123"; $0.windows[0].slot = "native-123" },
            { $0.windows[0].rect.width = -1 }
        ]
        for edit in edits {
            var invalid = record
            var checkpoint = try capture()
            edit(&checkpoint)
            invalid.checkpoint = checkpoint
            let store = WorkspaceStore(url: url)
            #expect(!store.save([invalid]))
            #expect(!FileManager.default.fileExists(atPath: url.path))
            let json = String(decoding: try JSONEncoder().encode(invalid), as: UTF8.self)
            let source = Data(#"{"version":1,"records":[\#(json)]}"#.utf8)
            try source.write(to: url)
            #expect(store.load().isEmpty)
            #expect(store.problem != nil)
            #expect(!store.save([]))
            #expect(try Data(contentsOf: url) == source)
            try FileManager.default.removeItem(at: url)
        }
    }

    @Test func corruptFutureAndUnknownFieldsBlockSavesUntilSuccessfulReload() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(url: url)
        var workspace = record
        workspace.checkpoint = try capture()
        try #require(store.save([workspace]))
        let json = try String(contentsOf: url, encoding: .utf8)
        for invalid in ["{", #"{"version":2,"records":[]}"#, #"{"version":1,"records":[],"command":"open"}"#,
                        json.replacingOccurrences(of: #""id":"#, with: #""image":"data","id":"#),
                        json.replacingOccurrences(of: #""rect":"#, with: #""windowTitle":"private","rect":"#)] {
            let source = Data(invalid.utf8)
            try source.write(to: url)
            #expect(store.load().isEmpty)
            #expect(store.problem != nil)
            #expect(!store.save([]))
            #expect(try Data(contentsOf: url) == source)
            try FileManager.default.removeItem(at: url)
            #expect(!store.save([]))
            #expect(store.load().isEmpty)
            #expect(store.problem == nil)
        }
        #expect(store.save([record]))
    }

    @Test func externalCreationEditAndDeletionAreNeverOverwritten() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(url: url)
        #expect(store.load().isEmpty)
        try #require(WorkspaceStore(url: url).save([record]))
        #expect(!store.save([]))
        #expect(!WorkspaceStore(url: url).save([]))
        #expect(store.load() == [record])
        let edit = try Data(contentsOf: url) + Data(" ".utf8)
        try edit.write(to: url, options: .atomic)
        #expect(!store.save([]))
        #expect(try Data(contentsOf: url) == edit)
        #expect(store.load() == [record])
        try FileManager.default.removeItem(at: url)
        #expect(!store.save([record]))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func linksAreRejectedEvenWhenDanglingOrReplacingIdenticalBytes() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(url: url)
        try #require(store.save([record]))
        let target = directory.appendingPathComponent("target")
        try FileManager.default.moveItem(at: url, to: target)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        #expect(!store.save([]))
        #expect(WorkspaceStore(url: target).load() == [record])
        #expect(store.load().isEmpty)
        #expect(store.problem != nil)
        try FileManager.default.removeItem(at: target)
        #expect(store.load().isEmpty)
        #expect(store.problem != nil)
        #expect(!store.save([record]))
        #expect(!WorkspaceStore(url: url).save([record]))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: url.path) == target.path)
    }

    @Test func aFolderOrLinkedParentCannotBecomeTheStore() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let folder = WorkspaceStore(url: url)
        #expect(folder.load().isEmpty)
        #expect(folder.problem != nil)
        #expect(!folder.save([record]))
        let link = directory.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        let redirected = WorkspaceStore(url: link.appendingPathComponent("Workspaces.json"))
        #expect(redirected.load().isEmpty)
        #expect(redirected.problem != nil)
        #expect(!redirected.save([record]))
        #expect(!WorkspaceStore(url: link.appendingPathComponent("Workspaces.json")).save([record]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty)
    }

    @Test func oversizedFilesAndSavesKeepExistingBytes() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(url: url)
        try #require(store.save([record]))
        var bytes = try Data(contentsOf: url)
        bytes.append(Data(repeating: 32, count: WorkspaceStore.maximumBytes - bytes.count))
        try bytes.write(to: url)
        #expect(store.load() == [record])
        var large = try capture()
        let app = "com." + String(repeating: "a", count: 220)
        for index in 2...64 {
            let id = "slot-\(index)"
            large.slots.append(.init(id: id, bundleID: app))
            large.windows.append(.init(slot: id, rect: large.windows[0].rect))
        }
        let many = (1...20).map {
            WorkspaceStore.Record(id: UUID(), name: "Workspace \($0)", defaultLayoutFile: nil,
                                  remindAtSignIn: false, checkpoint: large)
        }
        #expect(!store.save(many))
        #expect(try Data(contentsOf: url) == bytes)
        bytes.append(32)
        try bytes.write(to: url)
        #expect(store.load().isEmpty)
        #expect(store.problem != nil)
        #expect(!store.save([]))
        #expect(try Data(contentsOf: url) == bytes)
    }
}

extension WorkspaceStoreTests {
    @Test func reservationsAreExplicitBoundedAndUnique() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(url: url)
        var writing = record
        #expect(store.save([writing]))
        #expect(store.load().first?.reservation == nil)
        let uuid = UUID()
        writing.reservation = .init(display: uuid, position: 2)
        writing.followsChanges = true
        #expect(store.save([writing]))
        #expect(store.load() == [writing])
        var duplicate = writing
        duplicate.id = UUID()
        duplicate.name = "Other"
        #expect(!store.save([writing, duplicate]))
        duplicate.reservation = .init(display: uuid, position: 17)
        #expect(!store.save([duplicate]))
        duplicate.reservation = .init(display: uuid, position: 3)
        duplicate.remindAtSignIn = true
        #expect(!store.save([duplicate]))
        #expect(store.load() == [writing])
    }
}
